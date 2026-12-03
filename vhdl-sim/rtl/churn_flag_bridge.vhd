-- =============================================================================
-- churn_flag_bridge.vhd  --  connects Ben's Churn Engine to the Flag Table (Dec 3)
-- -----------------------------------------------------------------------------
-- Why this exists (found by Michael, Dec 3): the Flag Table and Ben's Churn
-- Engine do not fit together directly, so a top level with both does not build.
--   1. The engine writes its flags at PHYSICAL places (where it is reading or
--      writing in RAM). The Flag Table is indexed by the program's LOGICAL
--      address, because the program asks "where is MY block?".
--   2. The engine's flag_addr uses its own layout: row in bits 23..8, block
--      in bits BLK_IDX_W-1..0. The Flag Table takes the team's byte address:
--      Index (row) in 20..5, Block in 4..2.
--   3. The engine also NEEDS three inputs that a flag table does not produce:
--      ram_blk_is_erased (is the block at my RAM address already in a buffer?),
--      lowest_unchurned_row and all_rows_churned.
--   4. Nothing toggled the Flag Table's Epoch between churns.
-- This block fills all four gaps. The engine and the Flag Table are not changed.
--
-- What it does
--   * Engine flag event, Buff (engine just READ physical block p): the data that
--     was at p belongs to logical block Old^-1(p). Write Buff = 1, Mov = 0 there.
--     Skipped if p was already read (its data is already in a buffer and its
--     logical block may already be Mov = 1: writing again would undo that).
--   * Engine flag event, Mov (engine just WROTE physical block p): the data now
--     at p is logical block New^-1(p). Write Mov = 1, Buff = 0 there.
--     The inverse permutations use Ben's trick: the key with its 7 stage bytes
--     in reverse order, through the same permutation_network.
--     Buff and Mov never happen in the same cycle (the engine's states are
--     one-hot: Buff comes from s3/s4/s7_wait, Mov from s5/s8), so one Flag
--     Table write per event is enough.
--   * Physical "already read" bits, one per RAM block: set on Buff, cleared on
--     Mov. ram_blk_is_erased = the bit at the engine's ram_address, registered,
--     with the same-cycle event already applied (write-first).
--   * Row progress: a row is done when its LAST block gets its new data. The
--     lowest row not done goes to lowest_unchurned_row; all rows done ->
--     all_rows_churned. In hardware the search for the next row that is not
--     done moves one row per clock, so StartChurnOut is held low while it is
--     still moving (the engine waits in its idle state s1). Ben's structural
--     engine reads lowest_unchurned_row directly (it is not latched), so it
--     must not change while a row is in progress: it only changes after the
--     row's last block is written, when the engine is past s3.
--   * Epoch: after a churn every block has Mov = 1. When the next churn makes
--     its key (KeyShift), Epoch flips in the same clock edge as the keys
--     shift, so every block reads Mov = 0 again with no clearing pass.
--     A new churn starts on a new rising edge of StartChurnIn after
--     all_rows_churned; the row bits use the same epoch trick.
--
-- The Flag Table must be built with WRITE_FIRST => true: the program's request
-- router has to see a Buff written in this clock edge in this same edge, or a
-- program write can slip into a block the engine has just copied (the lost-write
-- race measured on Dec 1). request_path and amtd_system_top do this.
--
-- Wiring (names as on each entity):
--   churn_engine.flag_we/flag_mov/flag_buff/flag_addr/ram_address -> this
--   this.lowest_unchurned_row/all_rows_churned/ram_blk_is_erased -> churn_engine
--   this.StartChurnOut -> churn_engine.start_churn
--   this.FlagAddr/SetFlags/MovIn/BuffIn/Epoch -> flag_table Addr/SetFlags/MovIn/
--       BuffIn/Epoch (or request_path / amtd_mem_top FlagAddr/SetFlags/...)
--   key_storage.OldKey/NewKey -> OldKey/NewKey;  key_gen.NewKey -> KeyShift
--
-- ROW_BITS = 16 is the real size (65,536 rows); a smaller value is only for the
-- unit test (rows above 2**ROW_BITS are never used then). Like the Flag Table,
-- the bit arrays are not cleared by reset (block RAM); they start at 0.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity churn_flag_bridge is
    generic (
        ROW_BITS  : positive := 16;    -- rows tracked: 2**16 = 65,536
        BLK_IDX_W : positive := 3      -- log2(blocks per row): 3 -> 8 blocks of 32 bits
    );
    port (
        clk                  : in  std_logic;
        rst_n                : in  std_logic;
        -- keys (key_storage) and the cycle they change (key_gen NewKey)
        OldKey               : in  std_logic_vector(55 downto 0);
        NewKey               : in  std_logic_vector(55 downto 0);
        KeyShift             : in  std_logic;
        -- churn start: from the system, to the engine
        StartChurnIn         : in  std_logic;
        StartChurnOut        : out std_logic;
        -- Ben's Churn Engine
        flag_we              : in  std_logic;
        flag_mov             : in  std_logic;
        flag_buff            : in  std_logic;
        flag_addr            : in  std_logic_vector(31 downto 0);   -- physical: row 23..8, block BLK_IDX_W-1..0
        ram_address          : in  std_logic_vector(31 downto 0);   -- same layout
        lowest_unchurned_row : out std_logic_vector(15 downto 0);
        all_rows_churned     : out std_logic;
        ram_blk_is_erased    : out std_logic;
        -- Flag Table write port (logical byte address: Index 20..5, Block 4..2)
        FlagAddr             : out std_logic_vector(31 downto 0);
        SetFlags             : out std_logic;
        MovIn                : out std_logic;
        BuffIn               : out std_logic;
        Epoch                : out std_logic;
        -- observation
        RowDone              : out std_logic;                       -- 1 cycle: a row got all its new data
        RowDoneIdx           : out std_logic_vector(15 downto 0);
        RowsDone             : out unsigned(ROW_BITS downto 0)
    );
end entity churn_flag_bridge;

architecture rtl of churn_flag_bridge is
    constant NROWS  : natural := 2 ** ROW_BITS;
    constant NPHYS  : natural := 2 ** (ROW_BITS + BLK_IDX_W);
    constant LASTBK : std_logic_vector(BLK_IDX_W - 1 downto 0) := (others => '1');

    type bits_t is array (natural range <>) of std_logic;
    signal phys_read : bits_t(0 to NPHYS - 1) := (others => '0');   -- '1': read, new data not yet here
    signal row_done_bits  : bits_t(0 to NROWS - 1) := (others => '0');   -- stored; done = bit xor row_epoch
    signal row_epoch : std_logic := '0';
    signal epoch_r   : std_logic := '0';
    signal flip_pend : std_logic := '0';   -- a churn finished: flip Epoch at the next key shift
    signal lowest    : unsigned(ROW_BITS downto 0) := (others => '0');
    signal all_done  : std_logic := '0';
    signal rows_cnt  : unsigned(ROW_BITS downto 0) := (others => '0');
    signal start_d   : std_logic := '0';
    signal erased_r  : std_logic := '0';
    signal row_pulse : std_logic := '0';
    signal row_idx_r : std_logic_vector(15 downto 0) := (others => '0');

    signal k_old_rev, k_new_rev : std_logic_vector(55 downto 0);
    signal ph_row16             : std_logic_vector(15 downto 0);
    signal ph_net, log_old32, log_new32 : std_logic_vector(31 downto 0);
    signal blk3                 : std_logic_vector(2 downto 0);
    signal p_idx                : natural range 0 to NPHYS - 1;
    signal p_was_read           : std_logic;
    signal ev_buff, ev_mov      : std_logic;   -- the two kinds of flag event that change something
    signal lowest_done          : std_logic;   -- the row at "lowest" is already done (still searching)

    function rev_stages(k : std_logic_vector(55 downto 0)) return std_logic_vector is
        variable r : std_logic_vector(55 downto 0);
    begin
        for s in 0 to 6 loop
            r(8*s + 7 downto 8*s) := k(8*(6 - s) + 7 downto 8*(6 - s));
        end loop;
        return r;
    end function;

    -- physical bit index: row (ROW_BITS low bits of 23..8) & block
    function phys_index(a : std_logic_vector(31 downto 0)) return natural is
    begin
        return to_integer(unsigned(a(8 + ROW_BITS - 1 downto 8))) * 2 ** BLK_IDX_W
             + to_integer(unsigned(a(BLK_IDX_W - 1 downto 0)));
    end function;

begin
    assert BLK_IDX_W <= 3 report "churn_flag_bridge: at most 8 blocks per row (Block field is bits 4..2)" severity failure;
    assert ROW_BITS <= 16 report "churn_flag_bridge: at most 16 row bits (Index field is bits 20..5)" severity failure;

    k_old_rev <= rev_stages(OldKey);
    k_new_rev <= rev_stages(NewKey);

    -- physical row from the engine's layout into the network window (20..5)
    ph_row16 <= flag_addr(23 downto 8);
    ph_net   <= "00000000000" & ph_row16 & "00000";

    u_inv_old : entity work.permutation_network      -- Old^-1: where the data that was read belongs
        port map (logical_address => ph_net, key => k_old_rev, physical_address => log_old32);
    u_inv_new : entity work.permutation_network      -- New^-1: whose data was just written
        port map (logical_address => ph_net, key => k_new_rev, physical_address => log_new32);

    blk3 <= std_logic_vector(resize(unsigned(flag_addr(BLK_IDX_W - 1 downto 0)), 3));

    p_idx      <= phys_index(flag_addr) when not is_x(flag_addr) else 0;
    p_was_read <= phys_read(p_idx);

    ev_buff <= flag_we and flag_buff and not p_was_read;
    ev_mov  <= flag_we and flag_mov;

    -- Flag Table write (combinational, written at the same edge as the event)
    SetFlags <= ev_buff or ev_mov;
    MovIn    <= ev_mov;
    BuffIn   <= ev_buff;
    FlagAddr <= "00000000000" & log_new32(20 downto 5) & blk3 & "00" when flag_mov = '1' else
                "00000000000" & log_old32(20 downto 5) & blk3 & "00";
    Epoch    <= epoch_r;

    -- row search
    lowest_done <= (row_done_bits(to_integer(lowest(ROW_BITS - 1 downto 0))) xor row_epoch)
                   when lowest < NROWS else '0';
    StartChurnOut <= StartChurnIn and (all_done or not lowest_done);

    process (clk)
        variable q, r     : natural;
        variable mark     : boolean;
        variable next_low : unsigned(ROW_BITS downto 0);
    begin
        if rising_edge(clk) then
            row_pulse <= '0';
            if rst_n = '0' then
                epoch_r   <= '0';
                flip_pend <= '0';
                lowest    <= (others => '0');
                all_done  <= '0';
                rows_cnt  <= (others => '0');
                start_d   <= '0';
                erased_r  <= '0';
            else
                start_d <= StartChurnIn;

                -- 1. physical "already read" bits
                if ev_buff = '1' then
                    phys_read(p_idx) <= '1';
                elsif ev_mov = '1' then
                    phys_read(p_idx) <= '0';
                end if;

                -- 2. ram_blk_is_erased for the engine's current RAM address (write-first)
                if not is_x(ram_address) then
                    q := phys_index(ram_address);
                    if flag_we = '1' and not is_x(flag_addr) and q = p_idx then
                        erased_r <= not flag_mov;        -- Mov: new data here; Buff: read
                    else
                        erased_r <= phys_read(q);
                    end if;
                end if;

                -- 3. row progress: a row is done when its last block gets its new data
                mark := ev_mov = '1' and flag_addr(BLK_IDX_W - 1 downto 0) = LASTBK;
                r    := to_integer(unsigned(flag_addr(8 + ROW_BITS - 1 downto 8)));
                if mark then
                    row_done_bits(r) <= not row_epoch;
                    rows_cnt    <= rows_cnt + 1;
                    row_pulse   <= '1';
                    row_idx_r   <= flag_addr(23 downto 8);
                end if;
                next_low := lowest;
                if all_done = '0' and lowest < NROWS then
                    if lowest_done = '1' or (mark and r = to_integer(lowest)) then
                        next_low := lowest + 1;
                    end if;
                end if;
                lowest <= next_low;
                if all_done = '0' and next_low = NROWS then
                    all_done  <= '1';
                    flip_pend <= '1';
                end if;

                -- 4. Epoch flips with the key shift that starts the next churn
                if KeyShift = '1' and flip_pend = '1' then
                    epoch_r   <= not epoch_r;
                    flip_pend <= '0';
                end if;

                -- 5. a new churn request after a finished churn: every row "not done" again
                if StartChurnIn = '1' and start_d = '0' and all_done = '1' then
                    row_epoch <= not row_epoch;
                    lowest    <= (others => '0');
                    all_done  <= '0';
                    rows_cnt  <= (others => '0');
                end if;
            end if;
        end if;
    end process;

    lowest_unchurned_row <= std_logic_vector(resize(lowest(ROW_BITS - 1 downto 0), 16)) when lowest < NROWS
                            else std_logic_vector(to_unsigned(NROWS - 1, 16));
    all_rows_churned     <= all_done;
    ram_blk_is_erased    <= erased_r;
    RowDone              <= row_pulse;
    RowDoneIdx           <= row_idx_r;
    RowsDone             <= rows_cnt;
end architecture rtl;
