-- =============================================================================
-- tb_churn_engine_lite.vhd  --  Ben's full-churn test, low-memory version (Dec 2)
-- -----------------------------------------------------------------------------
-- Same test as Ben's churn_engine_tb.vhd (testbenches/vhdl/team): fill all 65,536 rows x 8
-- blocks under one key, run one full churn, check that every block sits at its
-- new-key place. Same TRNG, key shift, Beneš wiring and ideal-RAM handshake.
--
-- The only change: the 524,288-word RAM is a VHDL *variable* instead of a
-- signal. GHDL keeps a large bookkeeping record for every bit of a signal, so
-- Ben's version needs about 5.5 GB; this one needs a few hundred MB and runs on
-- an 8 GB laptop. The final check reads the RAM one row per clock through a
-- small read port (vr_row -> vr_data).
--
-- Generic BEHAVIOURAL = true tests Ben's behavioural architecture instead of
-- the structural one. Written by Brenden from Ben's testbench.
-- =============================================================================
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use std.textio.all;

entity tb_churn_engine_lite is
    generic (BEHAVIOURAL : boolean := false);
end entity tb_churn_engine_lite;

architecture sim of tb_churn_engine_lite is

    -- Full 16-bit space to preserve the 16-bit Benes bijection (65,536 rows)
    constant ROW_ADDR_W     : integer := 16;  
    constant BLK_IDX_W      : integer := 3;   -- 8 blocks per row
    constant BLOCKS_PER_ROW : integer := 8;
    constant DATA_W         : integer := 32;
    constant NUM_ROWS       : integer := 2 ** ROW_ADDR_W;
    constant CLK_PERIOD     : time    := 10 ns;

    -- TRNG & Key Storage Signals
    signal tb_trng_req          : std_logic := '0';
    signal trng_req_in          : std_logic;
    signal trng_valid           : std_logic;
    signal trng_rand_key        : std_logic_vector(55 downto 0);
    signal storage_old_key      : std_logic_vector(55 downto 0) := (others => '0');
    signal storage_new_key      : std_logic_vector(55 downto 0) := (others => '0');
    signal storage_old_key_rev  : std_logic_vector(55 downto 0);

    -- CPU Datapath Mux Signals
    signal cpu_logical_addr     : std_logic_vector(31 downto 0) := (others => '0');
    signal cpu_phys_old         : std_logic_vector(31 downto 0);
    signal cpu_phys_new         : std_logic_vector(31 downto 0);
    signal cpu_mux_y            : std_logic_vector(31 downto 0);

    -- Churn Engine Loop Signals
    signal curr_row_query_32b      : std_logic_vector(31 downto 0);
    signal churn_logical_recov_32b : std_logic_vector(31 downto 0);
    signal future_row_in_32b       : std_logic_vector(31 downto 0);

    -- Single Benes instance for TB Init & Verification
    signal tb_perm_in           : std_logic_vector(31 downto 0) := (others => '0');
    signal tb_perm_new_out      : std_logic_vector(31 downto 0);
    signal tb_init_we           : std_logic := '0';
    signal tb_init_phys_row     : integer range 0 to NUM_ROWS - 1 := 0;
    signal tb_init_logical_row  : integer range 0 to NUM_ROWS - 1 := 0;

    -- Churn Engine I/O
    signal clk                  : std_logic := '0';
    signal rst_n                : std_logic := '0';
    signal start_churn          : std_logic := '0';
    signal gen_new_key          : std_logic;

    signal curr_row_query       : std_logic_vector(ROW_ADDR_W - 1 downto 0);
    signal future_row_in        : std_logic_vector(ROW_ADDR_W - 1 downto 0);
    signal lowest_unchurned_row : std_logic_vector(ROW_ADDR_W - 1 downto 0) := (others => '0');
    signal all_rows_churned     : std_logic := '0';
    signal flag_we              : std_logic;
    signal flag_addr            : std_logic_vector(31 downto 0);
    signal flag_mov             : std_logic;
    signal flag_buff            : std_logic;
    signal ram_blk_is_erased    : std_logic;

    signal ram_req              : std_logic;
    signal ram_grant            : std_logic := '0';
    signal ram_rvalid           : std_logic := '0';
    signal ram_erase            : std_logic;
    signal ram_address          : std_logic_vector(31 downto 0);
    signal ram_data_out         : std_logic_vector(DATA_W - 1 downto 0);
    signal ram_data_in          : std_logic_vector(DATA_W - 1 downto 0) := (others => '0');
    signal ram_we               : std_logic;
    signal ram_oe               : std_logic;
    signal churn_done           : std_logic;

    type ram_t is array (0 to NUM_ROWS - 1, 0 to BLOCKS_PER_ROW - 1) of std_logic_vector(DATA_W - 1 downto 0);
    -- (the RAM itself is a variable inside ram_and_flags_proc; this is its read port for the final check)
    type row_words_t is array (0 to BLOCKS_PER_ROW - 1) of std_logic_vector(DATA_W - 1 downto 0);
    signal vr_row  : integer range 0 to NUM_ROWS - 1 := 0;
    signal vr_data : row_words_t := (others => (others => '0'));

    type blk_flag_t is array (0 to NUM_ROWS - 1, 0 to BLOCKS_PER_ROW - 1) of std_logic;
    signal flag_blk_in_buffer : blk_flag_t := (others => (others => '0'));
    signal flag_row_moved     : std_logic_vector(NUM_ROWS - 1 downto 0) := (others => '0');

    type ram_ctrl_t is (IDLE, WAIT_READ, ERASE_CHECK, WRITE_DONE);
    signal ram_ctrl     : ram_ctrl_t := IDLE;
    signal read_pending : std_logic := '0';
    signal latched_row  : integer range 0 to NUM_ROWS - 1 := 0;
    signal latched_blk  : integer range 0 to BLOCKS_PER_ROW - 1 := 0;
    signal sim_done     : boolean := false;
    function engine_name_f return string is
    begin
        if BEHAVIOURAL then return "behavioural"; else return "structural"; end if;
    end function;
    constant ENGINE_NAME : string := engine_name_f;

    function pack_32b_addr(row : integer; blk : integer) return std_logic_vector is
        variable addr : std_logic_vector(31 downto 0) := (others => '0');
    begin
        addr(23 downto 8) := std_logic_vector(to_unsigned(row, 16));
        addr(2 downto 0)  := std_logic_vector(to_unsigned(blk, BLK_IDX_W));
        return addr;
    end function;

    -- Ben's network permutes bits 20:5 since Michael's Dec 3 change (55976af; it was 23:8).
    -- The ENGINE still packs its own addresses with the row in 23:8 and the block in 2:0,
    -- so only the network's inputs and outputs move: net_addr() places a row at 20:5.
    function net_addr(row : integer) return std_logic_vector is
        variable addr : std_logic_vector(31 downto 0) := (others => '0');
    begin
        addr(20 downto 5) := std_logic_vector(to_unsigned(row, 16));
        return addr;
    end function;

    function make_data_tag(logical_r : integer; b : integer) return std_logic_vector is
        variable tag : std_logic_vector(DATA_W - 1 downto 0) := (others => '0');
    begin
        tag(31 downto 19) := (others => '1'); -- Non-zero marker
        tag(18 downto 3)  := std_logic_vector(to_unsigned(logical_r, 16));
        tag(2 downto 0)   := std_logic_vector(to_unsigned(b, 3));
        return tag;
    end function;

begin

    g_struct : if not BEHAVIOURAL generate
        uut : entity work.churn_engine(structural)
            generic map (
                ROW_ADDR_W => ROW_ADDR_W, BLK_IDX_W => BLK_IDX_W, BLOCKS_PER_ROW => BLOCKS_PER_ROW, DATA_W => DATA_W
            )
            port map (
                clk => clk, rst_n => rst_n, start_churn => start_churn, gen_new_key => gen_new_key,
                curr_row_query => curr_row_query, future_row_in => future_row_in,
                lowest_unchurned_row => lowest_unchurned_row, all_rows_churned => all_rows_churned,
                flag_we => flag_we, flag_addr => flag_addr, flag_mov => flag_mov, flag_buff => flag_buff,
                ram_blk_is_erased => ram_blk_is_erased, ram_req => ram_req, ram_grant => ram_grant,
                ram_rvalid => ram_rvalid, ram_erase => ram_erase, ram_address => ram_address,
                ram_data_in => ram_data_in, ram_data_out => ram_data_out, ram_we => ram_we,
                ram_oe => ram_oe, churn_done => churn_done
            );
    end generate;
    g_behav : if BEHAVIOURAL generate
        uut : entity work.churn_engine(behavioral)
            generic map (
                ROW_ADDR_W => ROW_ADDR_W, BLK_IDX_W => BLK_IDX_W, BLOCKS_PER_ROW => BLOCKS_PER_ROW, DATA_W => DATA_W
            )
            port map (
                clk => clk, rst_n => rst_n, start_churn => start_churn, gen_new_key => gen_new_key,
                curr_row_query => curr_row_query, future_row_in => future_row_in,
                lowest_unchurned_row => lowest_unchurned_row, all_rows_churned => all_rows_churned,
                flag_we => flag_we, flag_addr => flag_addr, flag_mov => flag_mov, flag_buff => flag_buff,
                ram_blk_is_erased => ram_blk_is_erased, ram_req => ram_req, ram_grant => ram_grant,
                ram_rvalid => ram_rvalid, ram_erase => ram_erase, ram_address => ram_address,
                ram_data_in => ram_data_in, ram_data_out => ram_data_out, ram_we => ram_we,
                ram_oe => ram_oe, churn_done => churn_done
            );
    end generate;

    clk_proc : process
    begin
        while not sim_done loop
            clk <= '0'; wait for CLK_PERIOD / 2;
            clk <= '1'; wait for CLK_PERIOD / 2;
        end loop;
        wait;
    end process;

    ----------------------------------------------------------------------------
    -- TRNG & Key Shift Logic
    ----------------------------------------------------------------------------
    trng_inst : entity work.trng_sim_model
        generic map (SEED1_INIT => 12345, SEED2_INIT => 67890)
        port map (clk => clk, rst_n => rst_n, req => trng_req_in, valid => trng_valid, rand_key => trng_rand_key);

    trng_req_in <= tb_trng_req or gen_new_key;

    process(clk, rst_n)
    begin
        if rst_n = '0' then
            storage_old_key <= (others => '0');
            storage_new_key <= (others => '0');
        elsif rising_edge(clk) then
            if trng_valid = '1' then
                storage_old_key <= storage_new_key;
                storage_new_key <= trng_rand_key;
            end if;
        end if;
    end process;

    gen_stage_rev: for s in 0 to 6 generate
        storage_old_key_rev(8*s + 7 downto 8*s) <= storage_old_key(8*(6 - s) + 7 downto 8*(6 - s));
    end generate gen_stage_rev;

    ----------------------------------------------------------------------------
    -- Hardware Component Instantiations for Datapaths
    ----------------------------------------------------------------------------
    perm_cpu_old : entity work.permutation_network
        port map(logical_address => cpu_logical_addr, key => storage_old_key, physical_address => cpu_phys_old);
    
    perm_cpu_new : entity work.permutation_network
        port map(logical_address => cpu_logical_addr, key => storage_new_key, physical_address => cpu_phys_new);

    cpu_mux_y <= cpu_phys_new when flag_row_moved(to_integer(unsigned(cpu_logical_addr(20 downto 5)))) = '1' else cpu_phys_old;

    curr_row_query_32b(20 downto 5)  <= curr_row_query;            -- network window (was 23:8)
    curr_row_query_32b(31 downto 21) <= (others => '0');
    curr_row_query_32b(4 downto 0)   <= (others => '0');

    perm_churn_rev : entity work.permutation_network
        port map(logical_address => curr_row_query_32b, key => storage_old_key_rev, physical_address => churn_logical_recov_32b);

    perm_churn_fwd : entity work.permutation_network
        port map(logical_address => churn_logical_recov_32b, key => storage_new_key, physical_address => future_row_in_32b);

    future_row_in <= future_row_in_32b(20 downto 5);

    -- Single permutation instance for TB initialization & verification
    perm_tb_new : entity work.permutation_network
        port map(logical_address => tb_perm_in, key => storage_new_key, physical_address => tb_perm_new_out);

    ram_blk_is_erased <= flag_blk_in_buffer(to_integer(unsigned(ram_address(23 downto 8))), to_integer(unsigned(ram_address(2 downto 0))))
                         when (rst_n = '1' and not is_x(ram_address)) else '0';

    ----------------------------------------------------------------------------
    -- Clocked RAM, Flag Table & O(1) Lowest Unchurned Row Tracker
    ----------------------------------------------------------------------------
    ram_and_flags_proc : process(clk, rst_n)
        variable ram          : ram_t := (others => (others => (others => '0')));
        variable r_int, b_int : integer;
        variable lowest_idx   : integer range 0 to NUM_ROWS := 0;
    begin
        if rst_n = '0' then
            ram_ctrl             <= IDLE;
            ram_grant            <= '0';
            ram_rvalid           <= '0';
            ram_data_in          <= (others => '0');
            read_pending         <= '0';
            flag_blk_in_buffer   <= (others => (others => '0'));
            flag_row_moved       <= (others => '0');
            lowest_idx           := 0;
            lowest_unchurned_row <= (others => '0');
            all_rows_churned     <= '0';

        elsif rising_edge(clk) then
            if tb_init_we = '1' then
                for b in 0 to BLOCKS_PER_ROW - 1 loop
                    ram(tb_init_phys_row, b) := make_data_tag(tb_init_logical_row, b);
                end loop;
            end if;

            if flag_we = '1' then
                r_int := to_integer(unsigned(flag_addr(23 downto 8)));
                b_int := to_integer(unsigned(flag_addr(2 downto 0)));
                if flag_buff = '1' then
                    flag_blk_in_buffer(r_int, b_int) <= '1';
                end if;
                if flag_mov = '1' then
                    flag_blk_in_buffer(r_int, b_int) <= '0';
                    if b_int = (BLOCKS_PER_ROW - 1) then
                        flag_row_moved(r_int) <= '1';
                        if r_int = lowest_idx then
                            lowest_idx := lowest_idx + 1;
                            while (lowest_idx < NUM_ROWS) and (flag_row_moved(lowest_idx) = '1') loop
                                lowest_idx := lowest_idx + 1;
                            end loop;
                            if lowest_idx = NUM_ROWS then
                                all_rows_churned <= '1';
                            else
                                lowest_unchurned_row <= std_logic_vector(to_unsigned(lowest_idx, ROW_ADDR_W));
                            end if;
                        end if;
                    end if;
                end if;
            end if;

            ram_grant  <= '0';
            ram_rvalid <= '0';

            case ram_ctrl is
                when IDLE =>
                    if ram_req = '1' then
                        r_int := to_integer(unsigned(ram_address(23 downto 8)));
                        b_int := to_integer(unsigned(ram_address(2 downto 0)));
                        latched_row <= r_int;
                        latched_blk <= b_int;
                        ram_grant   <= '1';

                        if ram_we = '1' then
                            ram(r_int, b_int) := ram_data_out;
                            ram_ctrl <= WRITE_DONE;
                        else
                            read_pending <= '1';
                            ram_ctrl     <= WAIT_READ;
                        end if;
                    end if;

                when WAIT_READ =>
                    if read_pending = '1' then
                        ram_data_in  <= ram(latched_row, latched_blk);
                        ram_rvalid   <= '1';
                        read_pending <= '0';
                    else
                        ram_ctrl <= ERASE_CHECK;
                    end if;

                when ERASE_CHECK =>
                    if ram_erase = '1' then
                        ram(latched_row, latched_blk) := (others => '0');
                    end if;
                    ram_ctrl <= IDLE;

                when WRITE_DONE =>
                    ram_ctrl <= IDLE;
            end case;

            -- read port for the final check (one row per clock)
            for b in 0 to BLOCKS_PER_ROW - 1 loop
                vr_data(b) <= ram(vr_row, b);
            end loop;
        end if;
    end process;

    ----------------------------------------------------------------------------
    -- Simulation Flow & Verification
    ----------------------------------------------------------------------------
    verify_proc : process
        variable expected_word : std_logic_vector(DATA_W - 1 downto 0);
        variable future_phys_r : integer;
        variable cycle_count   : integer := 0;
    begin
        rst_n <= '0'; start_churn <= '0'; tb_init_we <= '0';
        wait for CLK_PERIOD * 2;
        rst_n <= '1';
        wait until rising_edge(clk);

        -- 1. Generate initial key (placed into storage_new_key; S2_GEN_KEY will shift it to storage_old_key)
        tb_trng_req <= '1';
        for iter in 0 to 100 loop
            wait until rising_edge(clk);
            if trng_valid = '1' then exit; end if;
        end loop;
        assert trng_valid = '1' report "FAIL: TRNG never asserted valid for initial key!" severity failure;
        tb_trng_req <= '0';
        wait until rising_edge(clk);

        -- 2. Initialize all 65,536 rows of RAM using the initial key
        for logical_r in 0 to NUM_ROWS - 1 loop
            tb_perm_in <= net_addr(logical_r);
            wait for 1 ns;
            tb_init_phys_row    <= to_integer(unsigned(tb_perm_new_out(20 downto 5)));
            tb_init_logical_row <= logical_r;
            tb_init_we          <= '1';
            wait until rising_edge(clk);
        end loop;
        tb_init_we <= '0';
        wait for CLK_PERIOD * 17; -- Let TRNG entropy pool advance before churn

        -- 3. Start Churn Engine (S2_GEN_KEY will shift initial key -> OLD_KEY and generate NEW_KEY)
        start_churn <= '1';
        while churn_done /= '1' loop
            wait until rising_edge(clk);
            cycle_count := cycle_count + 1;
            assert cycle_count < 6000000 report "FAIL: Timeout during 16-bit Churn Algorithm" severity failure;
        end loop;
        start_churn <= '0';
        wait for 1 ns;

        report "================ CHURN KEYS ================";
        report "OLD_KEY: 0x" & to_hstring(storage_old_key);
        report "NEW_KEY: 0x" & to_hstring(storage_new_key);
        report "============================================";

        -- 4. Verify all 65,536 rows against NEW_KEY
        for logical_r in 0 to NUM_ROWS - 1 loop
            tb_perm_in <= net_addr(logical_r);
            wait for 1 ns;
            future_phys_r := to_integer(unsigned(tb_perm_new_out(20 downto 5)));
            vr_row <= future_phys_r;
            wait until rising_edge(clk);
            wait for 1 ns;
            for b in 0 to BLOCKS_PER_ROW - 1 loop
                expected_word := make_data_tag(logical_r, b);
                assert vr_data(b) = expected_word
                    report "FAIL: Mapping mismatch at logical row " & integer'image(logical_r) &
                           " (expected phys row " & integer'image(future_phys_r) & ")"
                    severity failure;
            end loop;
        end loop;

        report "SUCCESS: Full 65,536-row 16-bit Hardware Benes Network Churn passed in " &
               integer'image(cycle_count) & " cycles (lite testbench, " & ENGINE_NAME & " engine; all 524,288 blocks checked)." severity note;
        sim_done <= true;
        wait;
    end process;

end architecture sim;