-- =============================================================================
-- amtd_system_top.vhd  --  the whole AMTD controller in one simulation (Dec 1)
-- -----------------------------------------------------------------------------
-- Wires every team block together so a program's reads and writes and a full
-- churn share one RAM:
--
--   KeyGen + KeyStorage ............ Brenden   (components/key_generation)
--   Beneš permutation_network x7 ... Ben       (components/address_permutation, built from Michael's switch.vhd)
--   Churn Engine (structural) ...... Ben       (components/churn_engine)
--   Arbiter (arbiter_toplevel) ..... Satveer   (components/arbiter)
--   RAM (amtd_ram) ................. Brenden   (components/memory)
--   Flag Table (flag_table) ........ Brenden   (components/flag_table), per block, WRITE_FIRST
--   Churn-to-Flag-Table bridge ..... Brenden   (components/flag_table/churn_flag_bridge.vhd, Dec 3)
--   request router ................. this file
--
-- Address convention (Ben's Churn Engine): row = bits 23..8 (16 bits; the
-- network itself permutes 20..5, see below), block-in-row = bits BLK_IDX_W-1..0. One block = one 32-bit
-- word. RAM word address = row & block, which this file packs into bits
-- 20..2 of the byte address the Arbiter slices (toplevel_pkg ADDR_LSB = 2).
-- This needs RAM_ADDR_WIDTH = 19 in toplevel_pkg: Satveer set it on Dec 2
-- (a85200b). With the old 12 it would drop row bits 15..6 and alias 1,024 rows
-- together; run_system.sh still patches an old copy to 19 if it finds one.
--
-- Network window (Michael, Dec 3): permutation_network permutes address bits
-- 20..5, so rows go in and come out of the networks at 20..5 (win() below);
-- the engine's own addresses (flag_addr, ram_address) keep row 23..8.
--
-- FLAG_RTL = true (default, Dec 3): the Flag Table is Brenden's flag_table.vhd,
-- written through churn_flag_bridge.vhd, which turns the engine's PHYSICAL flag
-- events into LOGICAL Flag Table writes and makes the engine's status inputs.
-- This is what Michael's top level needs (the engine and the table did not fit
-- directly). FLAG_RTL = false: the behavioural model below (Dec 1), kept so
-- the two can be compared (run_system.sh --flag-model).
--
-- Flag Table + request router (behavioural model, simulation-only): the 2^19-entry
-- flag arrays are VHDL variables, like Ben's testbench. Its job:
--   * Engine side (as in Ben's churn_engine_tb): physical Buff flags ->
--     ram_blk_is_erased; rows whose new data has arrived -> lowest_unchurned_row
--     and all_rows_churned.
--   * Program side: per LOGICAL block, Mov (data is at its NEW-key place) and
--     Buff (data is in the engine's buffer right now). The engine writes its
--     flags at PHYSICAL addresses, so they are mapped back to logical blocks
--     with the inverse network (Ben's trick: the key with its 7 stage bytes in
--     reverse order gives the inverse permutation).
--   * Route each program access: Buff = 1 -> wait; Mov = 1 -> new key;
--     otherwise the old key. Before the first churn: the current (new) key.
--
-- HAZARD_GUARD / ENGINE_BEHAV (finding, Dec 1): Ben's BEHAVIOURAL engine sets
-- a block's Buff flag one cycle AFTER its read data returns, and the Arbiter
-- can grant the program in that very cycle. A program WRITE to that block then
-- lands in the old place after the engine has already copied the old data, and
-- is lost: tb_amtd_system's CE-05 test measured 24,243 such writes in one churn
-- (run_system.sh --behavioural). His STRUCTURAL engine (the default here) raises
-- Buff in the same cycle as the data, so the race cannot happen (0 lost writes).
-- HAZARD_GUARD = true holds the program for that one cycle instead, which also
-- fixes the behavioural version (run_system.sh --behavioural --guard).
--
-- Not connected: the engine's ram_erase (the Arbiter has no erase command;
-- erasing is not needed for correctness, the Buff flags carry that state).
--
-- DIAGRAM CHECK (Dec 2 hand-drawn system diagram): every block and bus matches
-- it, except two wires that fail when built exactly as drawn. Both versions are
-- kept behind generics so the failure can be shown (run_system.sh options):
--   --diagram-ram   RAM gets only ram_addr / ram_wdata / ram_we (no read strobe).
--                   The RAM then reads every cycle, OutValid is already '1' when
--                   the Arbiter starts waiting, and it takes the previous read's
--                   data: 1,999 of 2,000 DI-01 read-backs wrong. Built: the
--                   Arbiter's ram_en drives the RAM's ReadEnable.
--   --diagram-buff  Buff = 1 returns the engine's write data (churn_wdata) to the
--                   program instead of waiting. Wrong twice over: the engine holds
--                   up to a whole row in its row buffer but churn_wdata shows only
--                   the one block it is writing, and a program WRITE to a buffered
--                   block lands in the old place after it was copied, so it is
--                   lost: 26,763 wrong reads, 18,454 blocks wrong after the churn.
--                   Built: Buff = 1 holds the program's request until the block
--                   has landed (0 wrong).
-- Also not drawn but needed: the inverse Beneš that turns the engine's PHYSICAL
-- flag address into the logical one the Flag Table is indexed by and the
-- engine's status inputs (lowest_unchurned_row, all_rows_churned,
-- ram_blk_is_erased): components/flag_table/churn_flag_bridge.vhd since Dec 3; and the engine's
-- future-row lookup (old-key inverse, then new-key forward), below.
-- --read-first (run_system.sh): the Flag Table without WRITE_FIRST FAILS
-- (program writes land in blocks the engine has just copied).
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.toplevel_pkg.all;

entity amtd_system_top is
    generic (
        BLOCKS_PER_ROW : positive := 8;
        BLK_IDX_W      : positive := 3;      -- log2(BLOCKS_PER_ROW)
        HAZARD_GUARD   : boolean  := false;
        ENGINE_BEHAV   : boolean  := false;   -- true: Ben's behavioural churn_engine architecture
        STARVE_THRESH  : natural  := STARVE_LIMIT;
        -- Dec 2 system diagram, drawn literally (both false = what the team ships; see DIAGRAM CHECK below):
        DIAGRAM_RAM    : boolean  := false;   -- true: RAM gets only Address/DataIn/WriteEnable (no read strobe)
        DIAGRAM_BUFF   : boolean  := false;   -- true: Buff = 1 returns the engine's write data instead of waiting
        FLAG_RTL       : boolean  := true;    -- true: flag_table + churn_flag_bridge; false: behavioural flag model
        DEBUG_CYCLES   : natural  := 0        -- print this many cycles of handshakes once the churn starts
    );
    port (
        clk          : in  std_logic;
        rst_n        : in  std_logic;

        key_init     : in  std_logic;   -- 1-cycle pulse: make the first key before the program writes
        start_churn  : in  std_logic;   -- hold high until churn_done (as in Ben's testbench)
        churn_done   : out std_logic;

        -- Program port: logical row + block. Pulse cpu_start with the fields valid,
        -- then wait for cpu_done (write accepted, or read data on cpu_rdata).
        cpu_start    : in  std_logic;
        cpu_we       : in  std_logic;
        cpu_row      : in  std_logic_vector(15 downto 0);
        cpu_blk      : in  std_logic_vector(BLK_IDX_W - 1 downto 0);
        cpu_wdata    : in  std_logic_vector(31 downto 0);
        cpu_done     : out std_logic;
        cpu_rdata    : out std_logic_vector(31 downto 0);

        -- Observation (testbench, waveforms, demo trace)
        obs_old_key      : out std_logic_vector(55 downto 0);
        obs_new_key      : out std_logic_vector(55 downto 0);
        obs_churn_active : out std_logic;
        obs_rows_done    : out natural;                         -- rows whose new data has arrived
        obs_cpu_waiting  : out std_logic;                       -- held back by Buff or the guard
        obs_cpu_grant    : out std_logic;
        obs_churn_grant  : out std_logic;
        obs_cpu_phys_row : out std_logic_vector(15 downto 0);   -- where the last program access went
        obs_churn_req_rd : out std_logic;                       -- engine is asking to READ
        obs_churn_log_row: out std_logic_vector(15 downto 0);   -- ...the block of this logical row
        obs_churn_blk    : out std_logic_vector(BLK_IDX_W - 1 downto 0);
        obs_row_done     : out std_logic;   -- pulse: this physical row's new data has fully arrived
        obs_row_idx      : out natural;
        obs_hazard_hits  : out natural;   -- program write granted to the place the engine read 1 cycle ago
        obs_after_rd_grants : out natural; -- any program grant in the cycle right after a churn read returned
        obs_buff_reads   : out natural      -- DIAGRAM_BUFF: program reads answered from the engine's write data
    );
end entity amtd_system_top;

architecture mixed of amtd_system_top is

    constant NROWS : natural := 2 ** 16;
    constant NW    : natural := NROWS * BLOCKS_PER_ROW;   -- words (= blocks)

    signal greset : std_logic;

    -- keys
    signal gen_new_key, kg_gen, kg_new : std_logic;
    signal kg_key, k_old, k_new        : std_logic_vector(55 downto 0);
    signal k_old_rev, k_new_rev        : std_logic_vector(55 downto 0);
    signal init_pending, churn_active  : std_logic := '0';

    -- churn engine
    signal curr_row_query, future_row_in, lowest_unchurned_row : std_logic_vector(15 downto 0);
    signal all_rows_churned, ram_blk_is_erased                 : std_logic := '0';
    signal flag_we, flag_mov, flag_buff                        : std_logic;
    signal flag_addr, ce_addr                                  : std_logic_vector(31 downto 0);
    signal ce_req, ce_grant, ce_rvalid, ce_erase, ce_we, ce_oe : std_logic;
    signal ce_rdata, ce_wdata                                  : std_logic_vector(31 downto 0);
    signal ce_controls                                         : std_logic_vector(CHURN_CTRL_WIDTH - 1 downto 0);
    signal ce_byte_addr                                        : std_logic_vector(31 downto 0);

    -- address networks (32-bit in/out; permuted window 20..5 since Michael's Dec 3 change)
    signal cpu_log32, cpu_old32, cpu_new32  : std_logic_vector(31 downto 0);
    signal crq32, crq_log32, fut32          : std_logic_vector(31 downto 0);
    signal flag_log_old32, flag_log_new32   : std_logic_vector(31 downto 0);
    signal ce_log32                         : std_logic_vector(31 downto 0);

    -- arbiter <-> RAM
    signal arb_cpu_req, arb_cpu_we          : std_logic := '0';
    signal arb_cpu_addr, arb_cpu_wdata      : std_logic_vector(31 downto 0) := (others => '0');
    signal arb_cpu_rdata                    : std_logic_vector(31 downto 0);
    signal arb_cpu_rvalid, arb_cpu_grant    : std_logic;
    signal ram_en, ram_we, ram_rvalid       : std_logic;
    signal ram_addr                         : std_logic_vector(RAM_ADDR_WIDTH - 1 downto 0);
    signal ram_wdata, ram_rdata             : std_logic_vector(31 downto 0);

    -- request router
    type fe_state_t is (FE_IDLE, FE_WAIT_GRANT, FE_WAIT_DATA);
    signal fe_state   : fe_state_t := FE_IDLE;
    signal req_we     : std_logic := '0';
    signal req_row    : std_logic_vector(15 downto 0) := (others => '0');
    signal req_blk    : std_logic_vector(BLK_IDX_W - 1 downto 0) := (others => '0');
    signal req_wdata  : std_logic_vector(31 downto 0) := (others => '0');
    signal done_r     : std_logic := '0';
    signal rdata_r    : std_logic_vector(31 downto 0) := (others => '0');
    signal waiting_r  : std_logic := '0';
    signal phys_row_r : std_logic_vector(15 downto 0) := (others => '0');
    signal hazard_hits, after_rd_grants : natural := 0;
    signal ce_rvalid_d : std_logic := '0';
    signal ce_rd_addr  : std_logic_vector(31 downto 0) := (others => '0');
    signal buff_reads  : natural := 0;
    signal ram_we_in, ram_re_in : std_logic;

    -- engine status inputs: from the bridge (FLAG_RTL) or the behavioural model
    signal ce_start                                   : std_logic;
    signal beh_lowest                                 : std_logic_vector(15 downto 0) := (others => '0');
    signal beh_all, beh_erased                        : std_logic := '0';
    signal beh_rows_done                              : natural := 0;
    signal beh_row_pulse                              : std_logic := '0';
    signal beh_row_idx                                : natural := 0;
    -- Flag Table (RTL) + bridge
    signal br_start, br_all, br_erased                : std_logic;
    signal br_lowest                                  : std_logic_vector(15 downto 0);
    signal ft_addr, prog_addr                         : std_logic_vector(31 downto 0);
    signal ft_set, ft_movin, ft_buffin, ft_epoch      : std_logic;
    signal ft_mov, ft_buff                            : std_logic;
    signal br_row_done                                : std_logic;
    signal br_row_idx                                 : std_logic_vector(15 downto 0);
    signal br_rows_done                               : unsigned(16 downto 0);

    function rev_stages(k : std_logic_vector(55 downto 0)) return std_logic_vector is
        variable r : std_logic_vector(55 downto 0);
    begin
        for s in 0 to 6 loop
            r(8*s + 7 downto 8*s) := k(8*(6 - s) + 7 downto 8*(6 - s));
        end loop;
        return r;
    end function;

    function win(row : std_logic_vector(15 downto 0)) return std_logic_vector is
    begin
        return "00000000000" & row & "00000";   -- network window 20..5 (Michael, Dec 3)
    end function;

    function word_of(row : std_logic_vector(15 downto 0); blk : std_logic_vector) return natural is
    begin
        return to_integer(unsigned(row)) * BLOCKS_PER_ROW + to_integer(unsigned(blk));
    end function;

    -- RAM word address (row & block) placed in byte-address bits 20..2
    function pack(row : std_logic_vector(15 downto 0); blk : std_logic_vector) return std_logic_vector is
        variable a : std_logic_vector(31 downto 0) := (others => '0');
    begin
        a(ADDR_LSB + BLK_IDX_W + 15 downto ADDR_LSB + BLK_IDX_W) := row;
        a(ADDR_LSB + BLK_IDX_W - 1 downto ADDR_LSB) := blk;
        return a;
    end function;

begin
    assert 2 ** BLK_IDX_W = BLOCKS_PER_ROW
        report "amtd_system_top: BLOCKS_PER_ROW must be 2**BLK_IDX_W" severity failure;
    assert RAM_ADDR_WIDTH >= 16 + BLK_IDX_W
        report "amtd_system_top: toplevel_pkg RAM_ADDR_WIDTH is too small for 65,536 rows (build with run_system.sh)"
        severity failure;

    greset <= not rst_n;

    ---------------------------------------------------------------- keys (Brenden)
    kg_gen <= gen_new_key or key_init;

    u_keygen : entity work.key_gen
        port map (clk => clk, Greset => greset, Gen => kg_gen, EntropyIn => '0',
                  Key => kg_key, NewKey => kg_new);

    u_keys : entity work.key_storage
        port map (clk => clk, Greset => greset, Shift => kg_new, KeyIn => kg_key,
                  OldKey => k_old, NewKey => k_new);

    k_old_rev <= rev_stages(k_old);
    k_new_rev <= rev_stages(k_new);

    -- The first key (key_init) only sets up the layout; every later key starts a churn epoch.
    process (clk)
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                init_pending <= '0';
                churn_active <= '0';
            else
                if key_init = '1' then
                    init_pending <= '1';
                end if;
                if kg_new = '1' then
                    if init_pending = '1' then
                        init_pending <= '0';
                    else
                        churn_active <= '1';
                    end if;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------- Beneš networks (Ben)
    cpu_log32 <= win(req_row);
    u_cpu_old : entity work.permutation_network
        port map (logical_address => cpu_log32, key => k_old, physical_address => cpu_old32);
    u_cpu_new : entity work.permutation_network
        port map (logical_address => cpu_log32, key => k_new, physical_address => cpu_new32);

    -- churn: future row = P_new(P_old^-1(current row)), as in Ben's testbench
    crq32 <= win(curr_row_query);
    u_ch_inv : entity work.permutation_network
        port map (logical_address => crq32, key => k_old_rev, physical_address => crq_log32);
    u_ch_fwd : entity work.permutation_network
        port map (logical_address => crq_log32, key => k_new, physical_address => fut32);
    future_row_in <= fut32(20 downto 5);

    -- flag writes (physical) -> logical blocks (behavioural model only; the bridge has its own)
    u_fl_old : entity work.permutation_network
        port map (logical_address => win(flag_addr(23 downto 8)), key => k_old_rev, physical_address => flag_log_old32);
    u_fl_new : entity work.permutation_network
        port map (logical_address => win(flag_addr(23 downto 8)), key => k_new_rev, physical_address => flag_log_new32);

    -- observation: which logical block the engine is touching
    u_ce_log : entity work.permutation_network
        port map (logical_address => win(ce_addr(23 downto 8)), key => k_old_rev, physical_address => ce_log32);

    ---------------------------------------------------------------- Churn Engine (Ben)
    g_struct : if not ENGINE_BEHAV generate
        u_churn : entity work.churn_engine(structural)
            generic map (ROW_ADDR_W => 16, BLK_IDX_W => BLK_IDX_W, BLOCKS_PER_ROW => BLOCKS_PER_ROW, DATA_W => 32)
            port map (
                clk => clk, rst_n => rst_n, start_churn => ce_start, gen_new_key => gen_new_key,
                curr_row_query => curr_row_query, future_row_in => future_row_in,
                lowest_unchurned_row => lowest_unchurned_row, all_rows_churned => all_rows_churned,
                flag_we => flag_we, flag_addr => flag_addr, flag_mov => flag_mov, flag_buff => flag_buff,
                ram_blk_is_erased => ram_blk_is_erased,
                ram_req => ce_req, ram_grant => ce_grant, ram_rvalid => ce_rvalid, ram_erase => ce_erase,
                ram_address => ce_addr, ram_data_in => ce_rdata, ram_data_out => ce_wdata,
                ram_we => ce_we, ram_oe => ce_oe, churn_done => churn_done
            );
    end generate;

    g_behav : if ENGINE_BEHAV generate
        u_churn : entity work.churn_engine(behavioral)
            generic map (ROW_ADDR_W => 16, BLK_IDX_W => BLK_IDX_W, BLOCKS_PER_ROW => BLOCKS_PER_ROW, DATA_W => 32)
            port map (
                clk => clk, rst_n => rst_n, start_churn => ce_start, gen_new_key => gen_new_key,
                curr_row_query => curr_row_query, future_row_in => future_row_in,
                lowest_unchurned_row => lowest_unchurned_row, all_rows_churned => all_rows_churned,
                flag_we => flag_we, flag_addr => flag_addr, flag_mov => flag_mov, flag_buff => flag_buff,
                ram_blk_is_erased => ram_blk_is_erased,
                ram_req => ce_req, ram_grant => ce_grant, ram_rvalid => ce_rvalid, ram_erase => ce_erase,
                ram_address => ce_addr, ram_data_in => ce_rdata, ram_data_out => ce_wdata,
                ram_we => ce_we, ram_oe => ce_oe, churn_done => churn_done
            );
    end generate;

    ce_byte_addr <= pack(ce_addr(23 downto 8), ce_addr(BLK_IDX_W - 1 downto 0));
    ce_controls(CHURN_REQ_BIT) <= ce_req;
    ce_controls(CHURN_WE_BIT)  <= ce_we;

    ---------------------------------------------------------------- Arbiter (Satveer)
    u_arb : entity work.arbiter_toplevel
        generic map (STARVE_THRESH => STARVE_THRESH)
        port map (
            clk => clk, rst_n => rst_n,
            cpu_addr => arb_cpu_addr, cpu_data => arb_cpu_wdata, cpu_req => arb_cpu_req, cpu_we => arb_cpu_we,
            cpu_rdata => arb_cpu_rdata, cpu_rvalid => arb_cpu_rvalid, cpu_grant => arb_cpu_grant,
            churn_addr => ce_byte_addr, churn_wdata => ce_wdata, churn_controls => ce_controls,
            churn_rdata => ce_rdata, churn_rvalid => ce_rvalid, churn_grant => ce_grant,
            ram_en => ram_en, ram_we => ram_we, ram_addr => ram_addr, ram_wdata => ram_wdata,
            ram_rdata => ram_rdata, ram_rvalid => ram_rvalid
        );

    ---------------------------------------------------------------- RAM (Brenden)
    -- As built: the Arbiter's ram_en qualifies both strobes. DIAGRAM_RAM: exactly the
    -- three wires on the Dec 2 diagram (ram_we -> Write Enable, no read strobe, so the
    -- RAM's ReadEnable stays at its default '1' and it reads every cycle it isn't writing).
    ram_we_in <= ram_we when DIAGRAM_RAM else (ram_en and ram_we);
    ram_re_in <= '1'    when DIAGRAM_RAM else (ram_en and not ram_we);
    u_ram : entity work.amtd_ram
        generic map (ADDR_BITS => 19, DATA_BITS => 32, MEM_BITS => 16 + BLK_IDX_W)
        port map (
            clk => clk, Greset => greset,
            Address => ram_addr(18 downto 0), DataIn => ram_wdata,
            WriteEnable => ram_we_in, ReadEnable => ram_re_in,
            Dout => ram_rdata, OutValid => ram_rvalid
        );

    ---------------------------------------------------------------- Flag Table (Brenden) + bridge
    g_flag_rtl : if FLAG_RTL generate
        u_bridge : entity work.churn_flag_bridge
            generic map (ROW_BITS => 16, BLK_IDX_W => BLK_IDX_W)
            port map (
                clk => clk, rst_n => rst_n,
                OldKey => k_old, NewKey => k_new, KeyShift => kg_new,
                StartChurnIn => start_churn, StartChurnOut => br_start,
                flag_we => flag_we, flag_mov => flag_mov, flag_buff => flag_buff, flag_addr => flag_addr,
                ram_address => ce_addr,
                lowest_unchurned_row => br_lowest, all_rows_churned => br_all, ram_blk_is_erased => br_erased,
                FlagAddr => ft_addr, SetFlags => ft_set, MovIn => ft_movin, BuffIn => ft_buffin, Epoch => ft_epoch,
                RowDone => br_row_done, RowDoneIdx => br_row_idx, RowsDone => br_rows_done
            );

        -- the program's LOGICAL block, in the team's byte-address layout (Index 20..5, Block 4..2)
        prog_addr <= "00000000000" & req_row & std_logic_vector(resize(unsigned(req_blk), 3)) & "00";

        u_flags : entity work.flag_table
            generic map (BLOCK_BITS => 19, OFFSET_BITS => 2, REGISTERED_READ => false, WRITE_FIRST => true)
            port map (
                clk => clk, Greset => greset,
                ProgramAddress => prog_addr, Mov => ft_mov, Buff => ft_buff,
                Addr => ft_addr, SetFlags => ft_set, MovIn => ft_movin, BuffIn => ft_buffin, Epoch => ft_epoch
            );

        ce_start             <= br_start;
        lowest_unchurned_row <= br_lowest;
        all_rows_churned     <= br_all;
        ram_blk_is_erased    <= br_erased;
        obs_rows_done        <= to_integer(br_rows_done);
        obs_row_done         <= br_row_done;
        obs_row_idx          <= to_integer(unsigned(br_row_idx));
    end generate;

    g_flag_beh : if not FLAG_RTL generate
        ce_start             <= start_churn;
        lowest_unchurned_row <= beh_lowest;
        all_rows_churned     <= beh_all;
        ram_blk_is_erased    <= beh_erased;
        obs_rows_done        <= beh_rows_done;
        obs_row_done         <= beh_row_pulse;
        obs_row_idx          <= beh_row_idx;
    end generate;

    ---------------------------------------------------------------- Flag model (behavioural) + request router
    process (clk)
        variable phys_buff : bit_vector(0 to NW - 1);
        variable log_mov   : bit_vector(0 to NW - 1);
        variable log_buff  : bit_vector(0 to NW - 1);
        variable row_moved : bit_vector(0 to NROWS - 1);
        variable lowest    : natural range 0 to NROWS := 0;
        variable rows_done : natural := 0;
        variable p, l, r, b: natural;
        variable phys_row  : std_logic_vector(15 downto 0);
        variable use_new   : boolean;
        variable hold      : boolean;
        variable f_mov, f_buff : boolean;   -- flags of the program's logical block
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                phys_buff := (others => '0');
                log_mov   := (others => '0');
                log_buff  := (others => '0');
                row_moved := (others => '0');
                lowest    := 0;
                rows_done := 0;
                beh_lowest  <= (others => '0');
                beh_all     <= '0';
                beh_erased  <= '0';
                fe_state    <= FE_IDLE;
                arb_cpu_req <= '0';
                done_r      <= '0';
                waiting_r   <= '0';
            else
                beh_row_pulse <= '0';
                -- 1. engine flag write from the last cycle (as in Ben's churn_engine_tb, plus logical flags)
                if not FLAG_RTL and flag_we = '1' then
                    r := to_integer(unsigned(flag_addr(23 downto 8)));
                    b := to_integer(unsigned(flag_addr(BLK_IDX_W - 1 downto 0)));
                    p := r * BLOCKS_PER_ROW + b;
                    if flag_buff = '1' and phys_buff(p) = '0' then
                        -- old data of this place is now in the engine's buffer
                        phys_buff(p) := '1';
                        l := word_of(flag_log_old32(20 downto 5), flag_addr(BLK_IDX_W - 1 downto 0));
                        log_buff(l) := '1';
                    end if;
                    if flag_mov = '1' then
                        -- the block that belongs here under the NEW key has arrived
                        phys_buff(p) := '0';
                        l := word_of(flag_log_new32(20 downto 5), flag_addr(BLK_IDX_W - 1 downto 0));
                        log_mov(l)  := '1';
                        log_buff(l) := '0';
                        if b = BLOCKS_PER_ROW - 1 then
                            row_moved(r) := '1';
                            rows_done := rows_done + 1;
                            beh_row_pulse <= '1';
                            beh_row_idx   <= r;
                            if r = lowest then
                                lowest := lowest + 1;
                                while lowest < NROWS and row_moved(lowest) = '1' loop
                                    lowest := lowest + 1;
                                end loop;
                                if lowest = NROWS then
                                    beh_all <= '1';
                                else
                                    beh_lowest <= std_logic_vector(to_unsigned(lowest, 16));
                                end if;
                            end if;
                        end if;
                    end if;
                end if;
                beh_rows_done <= rows_done;

                -- 2. engine's "is the block at my current address already in a buffer?"
                if not FLAG_RTL and not is_x(ce_addr) then
                    p := word_of(ce_addr(23 downto 8), ce_addr(BLK_IDX_W - 1 downto 0));
                    if phys_buff(p) = '1' then beh_erased <= '1'; else beh_erased <= '0'; end if;
                end if;

                -- 3. program requests
                done_r <= '0';
                case fe_state is
                    when FE_IDLE =>
                        arb_cpu_req <= '0';
                        waiting_r   <= '0';
                        if cpu_start = '1' then
                            req_we    <= cpu_we;
                            req_row   <= cpu_row;
                            req_blk   <= cpu_blk;
                            req_wdata <= cpu_wdata;
                            fe_state  <= FE_WAIT_GRANT;
                        end if;

                    when FE_WAIT_GRANT =>
                        if arb_cpu_req = '1' and arb_cpu_grant = '1' then
                            -- granted in the last cycle: the Arbiter has latched our address
                            arb_cpu_req <= '0';
                            waiting_r   <= '0';
                            if req_we = '1' then
                                done_r   <= '1';
                                fe_state <= FE_IDLE;
                            else
                                fe_state <= FE_WAIT_DATA;
                            end if;
                        else
                            -- (re)decide the route every cycle: flags may have changed
                            l := word_of(req_row, req_blk);
                            if FLAG_RTL then f_mov := ft_mov = '1'; f_buff := ft_buff = '1';
                            else             f_mov := log_mov(l) = '1'; f_buff := log_buff(l) = '1'; end if;
                            hold := (churn_active = '1' and f_buff and not DIAGRAM_BUFF)
                                    or (HAZARD_GUARD and ce_rvalid = '1');
                            if hold then
                                arb_cpu_req <= '0';
                                waiting_r   <= '1';
                            else
                                use_new  := churn_active = '0' or f_mov;
                                if use_new then phys_row := cpu_new32(20 downto 5);
                                else            phys_row := cpu_old32(20 downto 5); end if;
                                arb_cpu_addr  <= pack(phys_row, req_blk);
                                arb_cpu_we    <= req_we;
                                arb_cpu_wdata <= req_wdata;
                                arb_cpu_req   <= '1';
                                phys_row_r    <= phys_row;
                                waiting_r     <= '0';
                            end if;
                        end if;

                    when FE_WAIT_DATA =>
                        if arb_cpu_rvalid = '1' then
                            l := word_of(req_row, req_blk);
                            if FLAG_RTL then f_buff := ft_buff = '1'; else f_buff := log_buff(l) = '1'; end if;
                            if DIAGRAM_BUFF and churn_active = '1' and f_buff then
                                -- the diagram's Old/New data mux: Buff = 1 -> the engine's write data
                                rdata_r    <= ce_wdata;
                                buff_reads <= buff_reads + 1;
                            else
                                rdata_r    <= arb_cpu_rdata;
                            end if;
                            done_r   <= '1';
                            fe_state <= FE_IDLE;
                        end if;
                end case;
            end if;
        end if;
    end process;

    -- hazard monitor (observation only)
    process (clk)
    begin
        if rising_edge(clk) then
            ce_rvalid_d <= ce_rvalid;
            if ce_grant = '1' and ce_we = '0' then
                ce_rd_addr <= ce_byte_addr;
            end if;
            if arb_cpu_grant = '1' and ce_rvalid_d = '1' then
                after_rd_grants <= after_rd_grants + 1;
                if arb_cpu_we = '1' and arb_cpu_addr = ce_rd_addr then
                    hazard_hits <= hazard_hits + 1;
                end if;
            end if;
        end if;
    end process;
    g_dbg : if DEBUG_CYCLES > 0 generate
        process (clk)
            variable n : natural := 0;
            function b(x : std_logic) return string is begin return std_logic'image(x)(2 to 2); end function;
        begin
            if rising_edge(clk) and churn_active = '1' and n < DEBUG_CYCLES then
                n := n + 1;
                report "dbg ce_req=" & b(ce_req) & " ce_we=" & b(ce_we) & " ce_grant=" & b(ce_grant) &
                       " ce_rvalid=" & b(ce_rvalid) & " flag_we=" & b(flag_we) & " buff=" & b(flag_buff) &
                       " mov=" & b(flag_mov) & " ce_addr=" & to_hstring(ce_addr) &
                       " | cpu_req=" & b(arb_cpu_req) & " cpu_we=" & b(arb_cpu_we) & " cpu_grant=" & b(arb_cpu_grant) &
                       " cpu_addr=" & to_hstring(arb_cpu_addr) & " fe=" & fe_state_t'image(fe_state) &
                       " | ram_en=" & b(ram_en) & " ram_we=" & b(ram_we) & " ram_rvalid=" & b(ram_rvalid);
            end if;
        end process;
    end generate;

    obs_hazard_hits     <= hazard_hits;
    obs_after_rd_grants <= after_rd_grants;
    obs_buff_reads      <= buff_reads;

    cpu_done  <= done_r;
    cpu_rdata <= rdata_r;

    obs_old_key       <= k_old;
    obs_new_key       <= k_new;
    obs_churn_active  <= churn_active;
    obs_cpu_waiting   <= waiting_r;
    obs_cpu_grant     <= arb_cpu_grant;
    obs_churn_grant   <= ce_grant;
    obs_cpu_phys_row  <= phys_row_r;
    obs_churn_req_rd  <= ce_req and not ce_we;
    obs_churn_log_row <= ce_log32(20 downto 5);
    obs_churn_blk     <= ce_addr(BLK_IDX_W - 1 downto 0);

end architecture mixed;
