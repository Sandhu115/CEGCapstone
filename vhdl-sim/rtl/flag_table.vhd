-- =============================================================================
-- flag_table.vhd  --  "Flag Table" for the AMTD churn (CEG4912 Group 3)
-- -----------------------------------------------------------------------------
-- Two flags per LOGICAL block (65,536 blocks x 2 bits = 16 KB):
--   Mov  : the churn has already moved this block -> use the NEW key.
--          Drives the Old/New Mux select on the system diagram.
--   Buff : this block's data is currently sitting in the churn's move buffer
--          (not in RAM). Output only for now -- the diagram leaves it
--          unconnected; the Arbiter or Churn Engine can use it to stall.
--
-- Read side (CPU request path)
--   ProgramAddress : 32-bit logical byte address from the program. The block
--                    index is ProgramAddress(21 downto 6) (64-byte blocks,
--                    16-bit index). Base and offset bits are ignored.
--   Mov, Buff      : flags of that block.
--                    REGISTERED_READ = true  -> 1 cycle later (block RAM),
--                        lines up with a Beneš network that has a registered
--                        output (1 cycle), so the mux select and the two
--                        candidate addresses arrive together.
--                    REGISTERED_READ = false -> same cycle (distributed RAM),
--                        for a combinational Beneš network.
--
-- Write side (Churn Engine: "FlagsAdds", "Mov", "Buff" -> "Addr", "SetFlags")
--   Addr     : 32-bit logical byte address of the block to update
--   SetFlags : '1' at a rising edge writes MovIn and BuffIn for that block.
--              (A write strobe isn't drawn on the diagram; the table needs one
--              to know when the churn is writing. If Ben's churn engine only
--              ever SETS flags, tie SetFlags to MovIn or BuffIn.)
--   MovIn, BuffIn : the new flag values
--
-- Epoch (optional, defaults to '0'): Michael's trick so the Mov flags never
-- need clearing. Stored bit = MovIn xor Epoch; Mov output = stored xor Epoch.
-- At the end of a churn every block has Mov = 1; the churn engine then flips
-- Epoch for the next churn and every block reads Mov = 0 again, with no
-- 65,536-cycle clearing pass. Buff is not affected by Epoch.
--
-- Greset (active HIGH, synchronous) clears the read register and blocks writes
-- but keeps the table (block RAM can't be cleared in one cycle). After reset
-- both keys are zero, so Old and New map identically and Mov doesn't matter.
-- Read-during-write to the same block: REGISTERED_READ gives the OLD flags.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity flag_table is
    generic (
        BLOCK_BITS      : positive := 16;
        OFFSET_BITS     : natural  := 6;
        REGISTERED_READ : boolean  := true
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
begin
    assert OFFSET_BITS + BLOCK_BITS <= 32
        report "flag_table: block index does not fit in a 32-bit address" severity failure;

    r_idx <= to_integer(unsigned(ProgramAddress(OFFSET_BITS + BLOCK_BITS - 1 downto OFFSET_BITS)));
    w_idx <= to_integer(unsigned(Addr(OFFSET_BITS + BLOCK_BITS - 1 downto OFFSET_BITS)));

    process (clk)
    begin
        if rising_edge(clk) then
            if Greset = '1' then
                rd_reg <= (others => '0');
            else
                if SetFlags = '1' then
                    table(w_idx) <= (MovIn xor Epoch) & BuffIn;
                end if;
                rd_reg <= table(r_idx);                   -- read-first
            end if;
        end if;
    end process;

    g_reg  : if REGISTERED_READ generate
        rd_flag <= rd_reg;
    end generate;
    g_comb : if not REGISTERED_READ generate
        rd_flag <= table(r_idx);
    end generate;

    Mov  <= rd_flag(1) xor Epoch;
    Buff <= rd_flag(0);
end architecture rtl;
