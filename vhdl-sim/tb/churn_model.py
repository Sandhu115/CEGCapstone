"""Reference model of the AMTD churn: CYCLE FOLLOWING with two move buffers
(Michael's Option B, design proposal step 4), at logical-block granularity.

It is a model for checking, not hardware: Ben's Churn Engine VHDL should do the
same moves in the same order, so the cocotb tests can compare against it.

State per logical block L (what the Flag Table holds):
    mov[L]  = 1 once the churn has moved L to its NEW home
    buff[L] = 1 while L's data sits in a move buffer instead of RAM
Where L's data is:  buffer          if buff[L]
                    RAM[P_new(L)]   if mov[L]
                    RAM[P_old(L)]   otherwise
RAM is modelled as {physical block: logical block whose data is there}.

One churn = for every unmoved block, follow its chain:
    take the chain's first block into a buffer (its old slot is now free);
    repeat: target = its NEW home; evict whatever lives there into the other
    buffer; write the buffered block into the target, mark it moved;
    continue with the evicted block -- until the target is the free slot.
Each block is read once and written once. Because the Beneš network permutes
BIT POSITIONS, P_new o P_old^-1 is itself a bit permutation, so every chain is
short (at most the order of that permutation -- 140 for 16 bits).
"""

from __future__ import annotations

import golden_model as gm


class ChurnModel:
    def __init__(self, n: int, old_key: int, new_key: int):
        self.n, self.N = n, 1 << n
        self.p_old = [gm.permute(b, old_key, n) for b in range(self.N)]
        self.p_new = [gm.permute(b, new_key, n) for b in range(self.N)]
        self.inv_old = [0] * self.N
        for L, p in enumerate(self.p_old):
            self.inv_old[p] = L
        self.ram = {p: L for L, p in enumerate(self.p_old)}   # data = owner's id
        self.mov = [0] * self.N
        self.buff = [0] * self.N
        self.buffer: dict[int, int] = {}
        self.reads = self.writes = 0
        self.max_buffered = 0
        self.chain_lengths: list[int] = []

    # ------------------------------------------------------------ queries
    def location(self, L: int) -> int:
        """Physical block the REQUEST PATH computes for L (key chosen by mov[L])."""
        return self.p_new[L] if self.mov[L] else self.p_old[L]

    def read(self, L: int) -> int:
        """What a correct controller returns for L: buffer if buff[L], else RAM."""
        return self.buffer[L] if self.buff[L] else self.ram.get(self.location(L))

    def read_ignoring_buff(self, L: int) -> int | None:
        """What you'd get if Buff were NOT wired (always read RAM)."""
        return self.ram.get(self.location(L))

    # ------------------------------------------------------------ moves
    def _to_buffer(self, L: int):
        self.buffer[L] = self.ram.pop(self.location(L))
        self.buff[L] = 1
        self.reads += 1
        self.max_buffered = max(self.max_buffered, len(self.buffer))

    def _write_new(self, L: int):
        self.ram[self.p_new[L]] = self.buffer.pop(L)
        self.buff[L] = 0
        self.mov[L] = 1
        self.writes += 1

    def steps(self):
        """Generator: performs the churn one primitive step at a time.
        Yields after every step so a test can check invariants or sync flags."""
        for start in range(self.N):
            if self.mov[start]:
                continue
            if self.p_new[start] == self.p_old[start]:      # fixed point: nothing to move
                self.mov[start] = 1
                self.chain_lengths.append(1)
                yield
                continue
            free_slot = self.p_old[start]
            self._to_buffer(start)                           # chain start -> buffer A
            yield
            cur, length = start, 1
            while True:
                target = self.p_new[cur]
                if target == free_slot:                      # chain closes
                    self._write_new(cur)
                    yield
                    break
                occupant = self.inv_old[target]
                self._to_buffer(occupant)                    # evict -> other buffer
                yield
                self._write_new(cur)                         # buffer -> target
                yield
                cur, length = occupant, length + 1
            self.chain_lengths.append(length)

    def run(self):
        for _ in self.steps():
            pass
        return self

    # ------------------------------------------------------------ invariants
    def integrity_ok(self) -> bool:
        return all(self.read(L) == L for L in range(self.N))

    def unbuffered_one_to_one(self) -> bool:
        locs = [self.location(L) for L in range(self.N) if not self.buff[L]]
        return len(locs) == len(set(locs))
