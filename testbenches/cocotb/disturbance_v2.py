"""Rowhammer disturbance model v0.2 (KAN-28 follow-up) -- a model of the VICTIM DRAM.

Purpose: decide what behaviour our emulated "DRAM" must show so the testbench can
judge whether AMTD keeps every row below the flip threshold within the time it has.
There is no real memory and no real data: a "flip" is just an event we record,
together with the LOGICAL block it would have hit. Nothing here touches real hardware.

The six behaviours (one per item on Brenden's list):

  1. Activations per physical row   act[row] counts how often each PHYSICAL row is
                                     opened in the current refresh window.
  2. Physical adjacency              neighbours(row) = rows within `blast_radius`.
                                     Optional `col_bits`: several blocks can share one
                                     DRAM row (row = block >> col_bits).
  3. Threshold (TRH)                 each activation adds 1 to the disturbance of every
                                     neighbour; a victim whose disturbance reaches TRH
                                     flips (once per window). Double-sided hammering
                                     therefore reaches TRH twice as fast.
     (+ physics detail)             opening a row restores its own charge, so the
                                     activated row's own disturbance goes back to 0.
  4. Bit flip                        recorded as a FlipEvent: physical row, the logical
                                     block it maps to, which bit, when (access number).
  5. Reset at each refresh window    refresh_window() clears every counter: all rows are
                                     recharged, an attacker must start over.
  6. Reset on churn / remap          remap(rows) is called when churn rewrites rows with
                                     relocated data: freshly written rows have no
                                     accumulated disturbance. A full remap rewrites every
                                     row. The caller also supplies the new
                                     physical->logical mapping so flips are reported
                                     against the right logical block.

Assumptions (state them in the report; change the parameters, not the code):
  * Each physical block is its own DRAM row unless col_bits > 0 (Interface Table E
    is still open: which address bits are row vs column vs bank).
  * Disturbance is additive and the same for every neighbour within blast_radius.
  * One flip per victim per window is enough to call it "affected".
  * TRH and window length are parameters; literature: ~10K DDR4, ~4.8K LPDDR4
    (Kim et al., ISCA 2020). Simulation runs use smaller, scaled values.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Callable


@dataclass
class FlipEvent:
    window: int            # which refresh window it happened in
    access: int            # access number (since the start of the run) that caused it
    physical_row: int      # the victim row in the "DRAM"
    logical_block: int | None  # the program's block that lives there (None if unknown)
    bit: int               # which bit (purely illustrative; there is no stored data)


@dataclass
class Stats:
    accesses: int = 0
    windows: int = 0
    remaps: int = 0
    max_act_per_window: int = 0        # M1
    max_disturbance: int = 0           # highest disturbance any victim reached
    flips: list[FlipEvent] = field(default_factory=list)


class DisturbanceModelV2:
    def __init__(
        self,
        num_blocks: int,
        trh: int,
        blast_radius: int = 1,
        col_bits: int = 0,
        window_accesses: int | None = None,
        flip_bit: int = 0,
        to_logical: Callable[[int], int] | None = None,
        activation_restores_row: bool = True,
    ):
        if trh < 1:
            raise ValueError("trh must be >= 1")
        self.col_bits = col_bits
        self.num_rows = num_blocks >> col_bits
        self.trh = trh
        self.blast_radius = blast_radius
        self.window_accesses = window_accesses
        self.flip_bit = flip_bit
        self.to_logical = to_logical          # physical block -> logical block (current key)
        self.activation_restores_row = activation_restores_row
        self.stats = Stats()
        self._new_window_state()

    # ---- behaviour 1 + 2: counting and adjacency ----------------------------------
    def row_of(self, physical_block: int) -> int:
        return physical_block >> self.col_bits

    def neighbours(self, row: int):
        for d in range(1, self.blast_radius + 1):
            for v in (row - d, row + d):
                if 0 <= v < self.num_rows:
                    yield v

    def activate(self, physical_block: int) -> None:
        """Call once per memory access, with the PHYSICAL block the controller produced."""
        row = self.row_of(physical_block)
        s = self.stats
        s.accesses += 1
        self.accesses_this_window += 1
        self.act[row] = self.act.get(row, 0) + 1
        s.max_act_per_window = max(s.max_act_per_window, self.act[row])
        if self.activation_restores_row:
            self.disturb.pop(row, None)       # opening a row recharges it
        # ---- behaviour 3: threshold ----------------------------------------------
        for v in self.neighbours(row):
            level = self.disturb.get(v, 0) + 1
            self.disturb[v] = level
            if level > s.max_disturbance:
                s.max_disturbance = level
            if level >= self.trh and v not in self.flipped:
                self._flip(v)
        # ---- behaviour 5 (automatic): refresh after window_accesses ----------------
        if self.window_accesses and self.accesses_this_window >= self.window_accesses:
            self.refresh_window()

    # ---- behaviour 4: bit flip (recorded, no data) ---------------------------------
    def _flip(self, victim_row: int) -> None:
        self.flipped.add(victim_row)
        block = victim_row << self.col_bits    # first block of that row
        logical = self.to_logical(block) if self.to_logical else None
        self.stats.flips.append(
            FlipEvent(self.stats.windows, self.stats.accesses, victim_row, logical, self.flip_bit)
        )

    # ---- behaviour 5: refresh window ----------------------------------------------
    def refresh_window(self) -> None:
        self.stats.windows += 1
        self._new_window_state()

    # ---- behaviour 6: churn / remap -----------------------------------------------
    def remap(self, rewritten_rows=None, to_logical: Callable[[int], int] | None = None) -> None:
        """Churn moved data. Rows it rewrote start clean; None = every row (full remap)."""
        self.stats.remaps += 1
        if to_logical is not None:
            self.to_logical = to_logical
        if rewritten_rows is None:
            self.disturb.clear()
            self.flipped.clear()
        else:
            for r in rewritten_rows:
                self.disturb.pop(r, None)
                self.flipped.discard(r)

    # ---- helpers --------------------------------------------------------------------
    def _new_window_state(self) -> None:
        self.act: dict[int, int] = {}       # sparse: only rows touched this window
        self.disturb: dict[int, int] = {}   # victim row -> accumulated disturbance
        self.flipped: set[int] = set()
        self.accesses_this_window = 0

    def flips_on_logical(self, logical_block: int) -> int:
        return sum(1 for f in self.stats.flips if f.logical_block == logical_block)
