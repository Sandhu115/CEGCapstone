-- =============================================================================
-- flag_table.vhd  --  "Flag Table" for the AMTD churn (CEG4912 Group 3)
-- -----------------------------------------------------------------------------
-- Two flags per LOGICAL BLOCK. With the team's address contract (Dec 2):
--   32-bit byte address = Base [31:21] | Index [20:5] | Block [4:2] | Byte [1:0]
-- a block is 32 bits, 8 blocks make a 32-byte line, 65,536 lines = 2 MB, so
-- there are 2**19 = 524,288 blocks x 2 flags = 1 Mbit (on the Arty A7-100T
-- about 32 of its 135 block RAMs). The table is indexed by Index & Block =
-- address bits [20:2], the same 19 bits the RAM uses.
-- Flags are per BLOCK, not per line, because Ben's Churn Engine moves a line
-- one block at a time: mid-move, some blocks of a line are at the new place
-- and some are still at the old one.
--   Mov  : the churn has already moved this block -> use the NEW key.
--          Drives the Old/New Mux select on the system diagram.
--   Buff : this block's data is currently sitting in a churn buffer, not in
--          RAM: the Arbiter must serve it from the buffer or stall.
--
-- Generics: BLOCK_BITS = 19 and OFFSET_BITS = 2 give the contract above
-- (index = address(OFFSET_BITS + BLOCK_BITS - 1 downto OFFSET_BITS)). Other
-- values are allowed for experiments (e.g. 16 and 5: one flag pair per line).
--
-- Read side (CPU request path)
--   ProgramAddress : 32-bit logical byte address from the program. Base and
--                    Byte bits are ignored.
--   Mov, Buff      : flags of that block.
--                    REGISTERED_READ = true  -> 1 cycle later (block RAM),
--                        for a Beneš network with a registered output.
--                    REGISTERED_READ = false -> same cycle (distributed RAM),
--                        for the combinational Beneš (request_path uses this
--                        since Michael's Dec 1 change).
--
-- Write side (Churn Engine: "FlagsAdds", "Mov", "Buff" -> "Addr", "SetFlags")
--   Addr     : 32-bit logical byte address of the block to update
--   SetFlags : '1' at a rising edge writes MovIn and BuffIn for that block.
--   MovIn, BuffIn : the new flag values
--   The engine's own flag_addr is a PHYSICAL row (23:8) and block (2:0): the
--   top level maps it to a logical block (inverse Beneš with the reversed key,
--   as Michael showed) and into this byte-address layout before writing.
--
-- Epoch (optional, defaults to '0'): Michael's trick so the Mov flags never
-- need clearing. Stored bit = MovIn xor Epoch; Mov output = stored xor Epoch.
-- At the end of a churn every block has Mov = 1; the churn engine then flips
-- Epoch for the next churn and every block reads Mov = 0 again, with no
-- clearing pass. Buff is not affected by Epoch.
--
-- Greset (active HIGH, synchronous) clears the read register and blocks writes
-- but keeps the table (block RAM can't be cleared in one cycle). After reset
-- both keys are zero, so Old and New map identically and Mov doesn't matter.
-- Read-during-write to the same block: by default the OLD flags (read-first).
-- WRITE_FIRST = true gives the NEW flags in the same cycle, like a block RAM in
-- WRITE_FIRST mode. Needed when Ben's Churn Engine drives the write port (through
-- churn_flag_bridge): the program's request must see a Buff written in this very
-- clock edge, or a program write can land in a block the engine has just copied.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity flag_table is
    generic (
        BLOCK_BITS      : positive := 19;     -- Index (16) & Block (3)
        OFFSET_BITS     : natural  := 2;      -- Byte bits [1:0] are ignored
        REGISTERED_READ : boolean  := true;
        WRITE_FIRST     : boolean  := false   -- true: a write is seen by the read port in the same cycle
    );
    port (
        clk            : in  std_logic;
        Greset         : in  std_logic;
        -- read side (CPU request path)
        ProgramAddress : in  std_logic_vector(31 downto 0);
        Mov            : out std_logic;
        Buff           : out std_logic;
        -- write side (Churn Engine)
        Addr           : in  std_logic_vector(31 downto 0);
        SetFlags       : in  std_logic;
        MovIn          : in  std_logic;
        BuffIn         : in  std_logic;
        Epoch          : in  std_logic := '0'
    );
end entity flag_table;

architecture rtl of flag_table is
    constant DEPTH : positive := 2 ** BLOCK_BITS;

    subtype flags_t is std_logic_vector(1 downto 0);        -- (1) = Mov (raw), (0) = Buff
    type    table_t is array (0 to DEPTH - 1) of flags_t;

    signal table   : table_t := (others => (others => '0'));
    signal rd_reg  : flags_t := (others => '0');
    signal rd_flag : flags_t;
    signal r_idx   : natural range 0 to DEPTH - 1;
    signal w_idx   : natural range 0 to DEPTH - 1;
    signal w_flag  : flags_t;
    signal fwd     : boolean;                               -- read and write hit the same block now
begin
    assert OFFSET_BITS + BLOCK_BITS <= 32
        report "flag_table: block index does not fit in a 32-bit address" severity failure;

    r_idx <= to_integer(unsigned(ProgramAddress(OFFSET_BITS + BLOCK_BITS - 1 downto OFFSET_BITS)));
    w_idx <= to_integer(unsigned(Addr(OFFSET_BITS + BLOCK_BITS - 1 downto OFFSET_BITS)));

    w_flag <= (MovIn xor Epoch) & BuffIn;
    fwd    <= WRITE_FIRST and SetFlags = '1' and Greset = '0' and r_idx = w_idx;

    process (clk)
    begin
        if rising_edge(clk) then
            if Greset = '1' then
                rd_reg <= (others => '0');
            else
                if SetFlags = '1' then
                    table(w_idx) <= w_flag;
                end if;
                if fwd then
                    rd_reg <= w_flag;                     -- write-first
                else
                    rd_reg <= table(r_idx);               -- read-first
                end if;
            end if;
        end if;
    end process;

    g_reg  : if REGISTERED_READ generate
        rd_flag <= rd_reg;
    end generate;
    g_comb : if not REGISTERED_READ generate
        rd_flag <= w_flag when fwd else table(r_idx);
    end generate;

    Mov  <= rd_flag(1) xor Epoch;
    Buff <= rd_flag(0);
end architecture rtl;
