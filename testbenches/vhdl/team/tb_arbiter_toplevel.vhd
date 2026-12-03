library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use work.toplevel_pkg.all;

entity tb_arbiter_toplevel is
end entity tb_arbiter_toplevel;

architecture sim of tb_arbiter_toplevel is

    constant CLK_PERIOD       : time    := 10 ns;
    constant STARVE_THRESH_TB : natural := 4;
    constant RAM_DEPTH        : natural := 2 ** RAM_ADDR_WIDTH; -- 4096 words

    -- Clock & Reset
    signal clk            : std_logic := '0';
    signal rst_n          : std_logic := '0';

    -- Master 0: CPU
    signal cpu_addr       : std_logic_vector(ADDR_WIDTH - 1 downto 0) := (others => '0');
    signal cpu_data       : std_logic_vector(DATA_WIDTH - 1 downto 0) := (others => '0');
    signal cpu_req        : std_logic := '0';
    signal cpu_we         : std_logic := '0';
    signal cpu_rdata      : std_logic_vector(DATA_WIDTH - 1 downto 0);
    signal cpu_rvalid     : std_logic;
    signal cpu_grant      : std_logic;

    -- Master 1: Churn Engine
    signal churn_addr     : std_logic_vector(ADDR_WIDTH - 1 downto 0) := (others => '0');
    signal churn_wdata    : std_logic_vector(DATA_WIDTH - 1 downto 0) := (others => '0');
    signal churn_controls : std_logic_vector(CHURN_CTRL_WIDTH - 1 downto 0) := (others => '0');
    signal churn_rdata    : std_logic_vector(DATA_WIDTH - 1 downto 0);
    signal churn_rvalid   : std_logic;
    signal churn_grant    : std_logic;

    -- Arbiter <-> RAM Signals
    signal ram_en         : std_logic;
    signal ram_we         : std_logic;
    signal ram_addr       : std_logic_vector(RAM_ADDR_WIDTH - 1 downto 0);
    signal ram_wdata      : std_logic_vector(DATA_WIDTH - 1 downto 0);
    signal arb_ram_rdata  : std_logic_vector(DATA_WIDTH - 1 downto 0);
    signal arb_ram_rvalid : std_logic;

    -- Raw outputs from behavioral_ram (before latency/fault injection)
    signal raw_ram_rdata  : std_logic_vector(DATA_WIDTH - 1 downto 0);
    signal raw_ram_rvalid : std_logic;

    -- Read-latency stall & fault injector signals
    signal extra_latency          : natural := 0;
    signal delay_cnt              : natural := 0;
    signal pending_read           : std_logic := '0';
    signal latched_rdata          : std_logic_vector(DATA_WIDTH - 1 downto 0) := (others => '0');
    signal delayed_rvalid         : std_logic := '0';
    signal delayed_rdata          : std_logic_vector(DATA_WIDTH - 1 downto 0) := (others => '0');
    signal inject_spurious_rvalid : std_logic := '0';

    -- Scoreboard & Statistics Counters
    type shadow_mem_t is array (0 to RAM_DEPTH - 1) of std_logic_vector(DATA_WIDTH - 1 downto 0);
    signal golden_mem     : shadow_mem_t := (others => (others => '0'));
    signal scoreboard_en  : boolean := true;
    signal cpu_rd_cnt     : natural := 0;
    signal cpu_wr_cnt     : natural := 0;
    signal churn_rd_cnt   : natural := 0;
    signal churn_wr_cnt   : natural := 0;

    signal sim_done       : boolean := false;

begin

    -- Clock generator
    clk <= not clk after CLK_PERIOD / 2 when not sim_done else '0';

    -- Device Under Test: Structural AMTD RAM Arbiter (defined in arbiter_toplevel.vhd)
    dut : entity work.arbiter_toplevel
        generic map (
            STARVE_THRESH => STARVE_THRESH_TB
        )
        port map (
            clk            => clk,
            rst_n          => rst_n,
            cpu_addr       => cpu_addr,
            cpu_data       => cpu_data,
            cpu_req        => cpu_req,
            cpu_we         => cpu_we,
            cpu_rdata      => cpu_rdata,
            cpu_rvalid     => cpu_rvalid,
            cpu_grant      => cpu_grant,
            churn_addr     => churn_addr,
            churn_wdata    => churn_wdata,
            churn_controls => churn_controls,
            churn_rdata    => churn_rdata,
            churn_rvalid   => churn_rvalid,
            churn_grant    => churn_grant,
            ram_en         => ram_en,
            ram_we         => ram_we,
            ram_addr       => ram_addr,
            ram_wdata      => ram_wdata,
            ram_rdata      => arb_ram_rdata,
            ram_rvalid     => arb_ram_rvalid
        );

    -- Backing Memory Model (32-bit word width, tagged initial contents)
    u_ram : entity work.behavioral_ram
        generic map (
            ROW_ADDR_W  => 16,
            BLK_IDX_W   => 3,
            DATA_W      => DATA_WIDTH,
            INIT_TAGGED => true
        )
        port map (
            clk        => clk,
            rst_n      => rst_n,
            ram_en     => ram_en,
            ram_we     => ram_we,
            ram_addr   => ram_addr,
            ram_wdata  => ram_wdata,
            ram_rdata  => raw_ram_rdata,
            ram_rvalid => raw_ram_rvalid
        );

    -- Mux between fault injection, direct 1-cycle RAM response, and stalled RAM response
    arb_ram_rvalid <= '1'            when inject_spurious_rvalid = '1' else
                      raw_ram_rvalid when extra_latency = 0          else
                      delayed_rvalid;

    arb_ram_rdata  <= x"BADF000D"    when inject_spurious_rvalid = '1' else
                      raw_ram_rdata  when extra_latency = 0          else
                      delayed_rdata;

    -- Read-latency delay injector for testing multi-cycle memory stalls
    latency_proc : process(clk, rst_n)
    begin
        if rst_n = '0' then
            delay_cnt      <= 0;
            pending_read   <= '0';
            latched_rdata  <= (others => '0');
            delayed_rvalid <= '0';
            delayed_rdata  <= (others => '0');
        elsif rising_edge(clk) then
            delayed_rvalid <= '0';

            if extra_latency > 0 then
                if raw_ram_rvalid = '1' then
                    latched_rdata <= raw_ram_rdata;
                    delay_cnt     <= extra_latency - 1;
                    pending_read  <= '1';
                elsif pending_read = '1' then
                    if delay_cnt = 0 then
                        delayed_rvalid <= '1';
                        delayed_rdata  <= latched_rdata;
                        pending_read   <= '0';
                    else
                        delay_cnt <= delay_cnt - 1;
                    end if;
                end if;
            else
                pending_read <= '0';
                delay_cnt    <= 0;
            end if;
        end if;
    end process;

    -- =========================================================================
    -- LAYER 1: Continuous Protocol Invariant Monitor
    -- =========================================================================
    protocol_monitor : process(clk)
        variable churn_wait_cycles : natural := 0;
    begin
        if rising_edge(clk) then
            if rst_n = '0' then
                churn_wait_cycles := 0;
            else
                -- 1. Mutual exclusion on master grants
                assert not (cpu_grant = '1' and churn_grant = '1')
                    report "INVARIANT FAIL: Simultaneous cpu_grant and churn_grant!" severity failure;

                -- 2. Mutual exclusion on demuxed read-valid strobes
                assert not (cpu_rvalid = '1' and churn_rvalid = '1')
                    report "INVARIANT FAIL: Simultaneous cpu_rvalid and churn_rvalid!" severity failure;

                -- 3. No unsolicited grants without an active request
                assert not (cpu_grant = '1' and cpu_req = '0')
                    report "INVARIANT FAIL: cpu_grant asserted while cpu_req = 0!" severity failure;
                assert not (churn_grant = '1' and churn_controls(CHURN_REQ_BIT) = '0')
                    report "INVARIANT FAIL: churn_grant asserted while churn_req = 0!" severity failure;

                -- 4. Bounded starvation wait time (liveness guarantee)
                if churn_controls(CHURN_REQ_BIT) = '1' and churn_grant = '0' then
                    churn_wait_cycles := churn_wait_cycles + 1;
                    assert churn_wait_cycles <= (STARVE_THRESH_TB + 12)
                        report "INVARIANT FAIL: Churn starved beyond theoretical bound (" &
                               integer'image(churn_wait_cycles) & " cycles)!" severity failure;
                else
                    churn_wait_cycles := 0;
                end if;
            end if;
        end if;
    end process;

    -- =========================================================================
    -- LAYER 2: Cycle-Accurate Golden Shadow-RAM Scoreboard
    -- =========================================================================
    scoreboard_proc : process(clk, rst_n)
        variable read_in_flight : boolean := false;
        variable exp_owner      : arbiter_owner_t := OWNER_NONE;
        variable exp_word_addr  : natural range 0 to RAM_DEPTH - 1 := 0;
        variable word_idx       : natural range 0 to RAM_DEPTH - 1;
    begin
        if rst_n = '0' then
            read_in_flight := false;
            exp_owner      := OWNER_NONE;
            exp_word_addr  := 0;
            for idx in 0 to RAM_DEPTH - 1 loop
                golden_mem(idx) <= std_logic_vector(to_unsigned(idx, DATA_WIDTH));
            end loop;

        elsif rising_edge(clk) then
            -- 1. Check read completions on active rvalid strobes
            if cpu_rvalid = '1' then
                assert scoreboard_en and read_in_flight and (exp_owner = OWNER_CPU)
                    report "SCOREBOARD FAIL: Unexpected or misrouted cpu_rvalid!" severity failure;
                assert cpu_rdata = golden_mem(exp_word_addr)
                    report "SCOREBOARD FAIL: CPU read mismatch at word " & integer'image(exp_word_addr)
                    severity failure;
                read_in_flight := false;
                exp_owner      := OWNER_NONE;
                cpu_rd_cnt     <= cpu_rd_cnt + 1;
            end if;

            if churn_rvalid = '1' then
                assert scoreboard_en and read_in_flight and (exp_owner = OWNER_CHURN)
                    report "SCOREBOARD FAIL: Unexpected or misrouted churn_rvalid!" severity failure;
                assert churn_rdata = golden_mem(exp_word_addr)
                    report "SCOREBOARD FAIL: Churn read mismatch at word " & integer'image(exp_word_addr)
                    severity failure;
                read_in_flight := false;
                exp_owner      := OWNER_NONE;
                churn_rd_cnt   <= churn_rd_cnt + 1;
            end if;

            -- 2. Mirror committed RAM writes into golden shadow memory
            if ram_en = '1' and ram_we = '1' then
                word_idx := to_integer(unsigned(ram_addr));
                golden_mem(word_idx) <= ram_wdata;
            end if;

            -- 3. Track newly accepted master grants
            if cpu_grant = '1' then
                if cpu_we = '1' then
                    cpu_wr_cnt <= cpu_wr_cnt + 1;
                else
                    assert not read_in_flight
                        report "SCOREBOARD FAIL: Overlapping CPU read dispatched while read already in flight!"
                        severity failure;
                    read_in_flight := true;
                    exp_owner      := OWNER_CPU;
                    exp_word_addr  := to_integer(unsigned(cpu_addr(ADDR_MSB downto ADDR_LSB)));
                end if;
            elsif churn_grant = '1' then
                if churn_controls(CHURN_WE_BIT) = '1' then
                    churn_wr_cnt <= churn_wr_cnt + 1;
                else
                    assert not read_in_flight
                        report "SCOREBOARD FAIL: Overlapping Churn read dispatched while read already in flight!"
                        severity failure;
                    read_in_flight := true;
                    exp_owner      := OWNER_CHURN;
                    exp_word_addr  := to_integer(unsigned(churn_addr(ADDR_MSB downto ADDR_LSB)));
                end if;
            end if;
        end if;
    end process;

    -- =========================================================================
    -- MAIN STIMULUS: Directed Tests (1-10) + Fault Injection (11) + Fuzzing (12)
    -- =========================================================================
    stim_proc : process
        variable saved_ram_addr : std_logic_vector(RAM_ADDR_WIDTH - 1 downto 0);
        variable seed1          : positive := 42;
        variable seed2          : positive := 1337;
        variable rand_val       : real;
        variable rand_hi        : natural;
        variable rand_lo        : natural;
        variable cpu_pending    : boolean := false;
        variable churn_pending  : boolean := false;
        variable cpu_was_gnt    : std_logic := '0';
        variable churn_was_gnt  : std_logic := '0';
    begin
        -- =====================================================================
        -- TEST 1: Asynchronous Reset & Idle State
        -- =====================================================================
        rst_n <= '0';
        wait for 2 * CLK_PERIOD;
        wait for 1 ns;

        assert cpu_grant = '0' and churn_grant = '0'
            report "T1 FAIL: Grants must be 0 during reset" severity failure;
        assert ram_en = '0' and ram_we = '0'
            report "T1 FAIL: RAM strobes must be 0 during reset" severity failure;
        assert cpu_rvalid = '0' and churn_rvalid = '0'
            report "T1 FAIL: Read-valids must be 0 during reset" severity failure;

        wait until rising_edge(clk);
        rst_n <= '1';
        wait for 2 * CLK_PERIOD;
        wait for 1 ns;

        assert cpu_grant = '0' and churn_grant = '0' and ram_en = '0'
            report "T1 FAIL: Arbiter did not remain idle when no requests active" severity failure;
        report "PASS: Test 1 - Reset & Idle";

        -- =====================================================================
        -- TEST 2: Single-Master Read/Write & Byte-to-Word Address Slicing
        -- =====================================================================
        cpu_addr <= x"00000010";
        cpu_data <= x"DEADBEEF";
        cpu_we   <= '1';
        cpu_req  <= '1';
        wait for 1 ns;
        assert cpu_grant = '1' and churn_grant = '0'
            report "T2a FAIL: CPU should receive immediate combinational grant in IDLE" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        assert cpu_grant = '0'
            report "T2a FAIL: cpu_grant must be a 1-cycle pulse" severity failure;
        assert ram_en = '1' and ram_we = '1' and ram_addr = std_logic_vector(to_unsigned(16#004#, RAM_ADDR_WIDTH)) and ram_wdata = x"DEADBEEF"
            report "T2a FAIL: Output register did not latch sliced addr/data/we properly" severity failure;
        cpu_req <= '0';
        cpu_we  <= '0';

        wait until rising_edge(clk);
        wait for 1 ns;
        assert ram_en = '0'
            report "T2a FAIL: ram_en must deassert after 1 cycle" severity failure;
        wait until rising_edge(clk);

        -- 2b. CPU Read back from 0x00000010
        cpu_addr <= x"00000010";
        cpu_we   <= '0';
        cpu_req  <= '1';
        wait for 1 ns;
        assert cpu_grant = '1' report "T2b FAIL: CPU read grant failed" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        cpu_req <= '0';
        assert ram_en = '1' and ram_we = '0' and ram_addr = std_logic_vector(to_unsigned(16#004#, RAM_ADDR_WIDTH))
            report "T2b FAIL: RAM read command mismatch" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        assert cpu_rvalid = '1' and churn_rvalid = '0' and cpu_rdata = x"DEADBEEF"
            report "T2b FAIL: CPU read demux or data mismatch" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        assert cpu_rvalid = '0' report "T2b FAIL: cpu_rvalid did not clear after 1 cycle" severity failure;

        -- 2c. Churn Write 0xCAFEBABE to 0x00000014
        wait until rising_edge(clk);
        churn_addr                    <= x"00000014";
        churn_wdata                   <= x"CAFEBABE";
        churn_controls(CHURN_REQ_BIT) <= '1';
        churn_controls(CHURN_WE_BIT)  <= '1';
        wait for 1 ns;
        assert churn_grant = '1' and cpu_grant = '0'
            report "T2c FAIL: Churn write grant failed" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        assert churn_grant = '0' and ram_en = '1' and ram_we = '1' and ram_addr = std_logic_vector(to_unsigned(16#005#, RAM_ADDR_WIDTH)) and ram_wdata = x"CAFEBABE"
            report "T2c FAIL: Churn write output registers mismatch" severity failure;
        churn_controls <= (others => '0');

        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- 2d. Churn Read back from 0x00000014
        churn_addr                    <= x"00000014";
        churn_controls(CHURN_REQ_BIT) <= '1';
        churn_controls(CHURN_WE_BIT)  <= '0';
        wait until rising_edge(clk);
        wait for 1 ns;
        churn_controls <= (others => '0');

        wait until rising_edge(clk);
        wait for 1 ns;
        assert churn_rvalid = '1' and cpu_rvalid = '0' and churn_rdata = x"CAFEBABE"
            report "T2d FAIL: Churn read demux or data mismatch" severity failure;

        wait until rising_edge(clk);
        wait until rising_edge(clk);
        report "PASS: Test 2 - Single-Master Reads/Writes & Slicing";

        -- =====================================================================
        -- TEST 3: Simultaneous Tie-Breaker (CPU Priority When Unstarved)
        -- =====================================================================
        cpu_addr                      <= x"00000010";
        cpu_we                        <= '0';
        cpu_req                       <= '1';
        churn_addr                    <= x"00000014";
        churn_controls(CHURN_REQ_BIT) <= '1';
        churn_controls(CHURN_WE_BIT)  <= '0';
        wait for 1 ns;
        assert cpu_grant = '1' and churn_grant = '0'
            report "T3 FAIL: CPU must win simultaneous tie when Churn is not starved" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        cpu_req <= '0';

        wait until rising_edge(clk);
        wait for 1 ns;
        assert cpu_rvalid = '1' and cpu_rdata = x"DEADBEEF" and churn_rvalid = '0'
            report "T3 FAIL: Tie-breaker read routed to wrong master" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        assert churn_grant = '1'
            report "T3 FAIL: Waiting Churn request should be granted after CPU completes" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        churn_controls <= (others => '0');

        wait until rising_edge(clk);
        wait for 1 ns;
        assert churn_rvalid = '1' and churn_rdata = x"CAFEBABE" and cpu_rvalid = '0'
            report "T3 FAIL: Subsequent Churn read data mismatch" severity failure;

        wait until rising_edge(clk);
        wait until rising_edge(clk);
        report "PASS: Test 3 - Simultaneous Tie-Breaker";

        -- =====================================================================
        -- TEST 4: Bus Locking During Churn Read & Post-Read Priority Check
        -- =====================================================================
        churn_addr                    <= x"00000014";
        churn_controls(CHURN_REQ_BIT) <= '1';
        churn_controls(CHURN_WE_BIT)  <= '0';

        wait until rising_edge(clk);
        wait for 1 ns;
        churn_controls <= (others => '0');
        cpu_addr       <= x"00000010";
        cpu_we         <= '0';
        cpu_req        <= '1';
        wait for 1 ns;
        assert cpu_grant = '0'
            report "T4 FAIL: CPU must not preempt an in-flight Churn read" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        assert churn_rvalid = '1' and cpu_rvalid = '0' and cpu_grant = '0'
            report "T4 FAIL: Churn read data must complete before CPU is granted" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        assert cpu_grant = '1'
            report "T4 FAIL: CPU should be granted immediately in CHECK_PRIORITY" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        cpu_req <= '0';

        wait until rising_edge(clk);
        wait for 1 ns;
        assert cpu_rvalid = '1' and cpu_rdata = x"DEADBEEF"
            report "T4 FAIL: CPU read after Churn unlock failed" severity failure;

        wait until rising_edge(clk);
        wait until rising_edge(clk);
        report "PASS: Test 4 - Bus Lock & Demux Isolation";

        -- =====================================================================
        -- TEST 5: Back-to-Back Write Turnaround (ARB_CHECK_PRIORITY)
        -- =====================================================================
        cpu_addr                      <= x"00000020";
        cpu_data                      <= x"11112222";
        cpu_we                        <= '1';
        cpu_req                       <= '1';
        churn_addr                    <= x"00000024";
        churn_wdata                   <= x"33334444";
        churn_controls(CHURN_REQ_BIT) <= '1';
        churn_controls(CHURN_WE_BIT)  <= '1';

        wait until rising_edge(clk);
        wait for 1 ns;
        assert ram_en = '1' and ram_addr = std_logic_vector(to_unsigned(16#008#, RAM_ADDR_WIDTH)) and ram_wdata = x"11112222"
            report "T5 FAIL: First write (CPU) not latched properly" severity failure;
        cpu_req <= '0';
        cpu_we  <= '0';

        wait until rising_edge(clk);
        wait for 1 ns;
        assert churn_grant = '1'
            report "T5 FAIL: Churn write should win immediately in CHECK_PRIORITY" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        assert ram_en = '1' and ram_addr = std_logic_vector(to_unsigned(16#009#, RAM_ADDR_WIDTH)) and ram_wdata = x"33334444"
            report "T5 FAIL: Second write (Churn) not latched properly" severity failure;
        churn_controls <= (others => '0');

        wait until rising_edge(clk);
        wait until rising_edge(clk);

        cpu_addr <= x"00000020";
        cpu_we   <= '0';
        cpu_req  <= '1';
        wait until rising_edge(clk);
        wait for 1 ns;
        cpu_req <= '0';
        wait until rising_edge(clk);
        wait for 1 ns;
        assert cpu_rvalid = '1' and cpu_rdata = x"11112222"
            report "T5 FAIL: Word 0x008 corrupted during back-to-back writes" severity failure;

        wait until rising_edge(clk);
        cpu_addr <= x"00000024";
        cpu_req  <= '1';
        wait until rising_edge(clk);
        wait for 1 ns;
        cpu_req <= '0';
        wait until rising_edge(clk);
        wait for 1 ns;
        assert cpu_rvalid = '1' and cpu_rdata = x"33334444"
            report "T5 FAIL: Word 0x009 corrupted during back-to-back writes" severity failure;

        wait until rising_edge(clk);
        wait until rising_edge(clk);
        report "PASS: Test 5 - Back-to-Back Write Turnaround";

        -- =====================================================================
        -- TEST 6: Partial-Stall Watchdog Reset (Dropping churn_req Clears Count)
        -- =====================================================================
        cpu_addr                      <= x"00000028";
        cpu_data                      <= x"55556666";
        cpu_we                        <= '1';
        cpu_req                       <= '1';
        churn_addr                    <= x"00000014";
        churn_controls(CHURN_REQ_BIT) <= '1';
        churn_controls(CHURN_WE_BIT)  <= '0';

        wait until rising_edge(clk);
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        wait for 1 ns;
        cpu_req        <= '0';
        cpu_we         <= '0';
        churn_controls <= (others => '0');

        wait until rising_edge(clk);
        wait for 1 ns;
        cpu_req                       <= '1';
        cpu_we                        <= '1';
        churn_controls(CHURN_REQ_BIT) <= '1';
        churn_controls(CHURN_WE_BIT)  <= '0';

        wait for 1 ns;
        assert cpu_grant = '1' and churn_grant = '0'
            report "T6 FAIL: Watchdog did not reset after churn_req deasserted" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        cpu_req        <= '0';
        cpu_we         <= '0';
        churn_controls <= (others => '0');
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        report "PASS: Test 6 - Partial-Stall Watchdog Reset";

        -- =====================================================================
        -- TEST 7: Starvation Preemption on Back-to-Back CPU Requests
        -- =====================================================================
        cpu_addr                      <= x"00000030";
        cpu_data                      <= x"AAAA0001";
        cpu_we                        <= '1';
        cpu_req                       <= '1';
        churn_addr                    <= x"00000010";
        churn_controls(CHURN_REQ_BIT) <= '1';
        churn_controls(CHURN_WE_BIT)  <= '0';

        wait until rising_edge(clk);
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        wait until rising_edge(clk);
        wait for 1 ns;
        assert churn_grant = '1' and cpu_grant = '0'
            report "T7 FAIL: Churn must preempt continuous CPU stream at STARVE_THRESH" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        cpu_req        <= '0';
        cpu_we         <= '0';
        churn_controls <= (others => '0');

        wait until rising_edge(clk);
        wait for 1 ns;
        assert churn_rvalid = '1' and churn_rdata = x"DEADBEEF" and cpu_rvalid = '0'
            report "T7 FAIL: Preempted Churn read did not return expected data" severity failure;

        wait until rising_edge(clk);
        wait until rising_edge(clk);
        report "PASS: Test 7 - Starvation Preemption";

        -- =====================================================================
        -- TEST 8: Variable Multi-Cycle Read Latency & Output Register Stability
        -- =====================================================================
        extra_latency                 <= 3;
        churn_addr                    <= x"00000018";
        churn_controls(CHURN_REQ_BIT) <= '1';
        churn_controls(CHURN_WE_BIT)  <= '0';

        wait until rising_edge(clk);
        wait for 1 ns;
        saved_ram_addr := ram_addr;
        assert saved_ram_addr = std_logic_vector(to_unsigned(16#006#, RAM_ADDR_WIDTH))
            report "T8 FAIL: Initial RAM read address mismatch" severity failure;
        churn_controls <= (others => '0');
        cpu_addr       <= x"00000034";
        cpu_data       <= x"BBBB0002";
        cpu_we         <= '1';
        cpu_req        <= '1';

        for cycle_idx in 1 to 4 loop
            wait until rising_edge(clk);
            wait for 1 ns;
            assert ram_addr = saved_ram_addr
                report "T8 FAIL: ram_addr changed while waiting for slow RAM read" severity failure;
            assert churn_rvalid = '0' and cpu_grant = '0'
                report "T8 FAIL: Premature valid or grant during multi-cycle RAM stall" severity failure;
        end loop;

        wait until rising_edge(clk);
        wait for 1 ns;
        assert churn_rvalid = '1' and churn_rdata = x"00000006" and cpu_rvalid = '0'
            report "T8 FAIL: Delayed Churn read data mismatch" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        assert cpu_grant = '1'
            report "T8 FAIL: CPU not granted after slow Churn read completed" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        cpu_req       <= '0';
        cpu_we        <= '0';
        extra_latency <= 0;

        wait until rising_edge(clk);
        wait until rising_edge(clk);
        report "PASS: Test 8 - Multi-Cycle Read Latency & Register Hold";

        -- =====================================================================
        -- TEST 9: Starvation Triggering Mid-CPU Read & Counter Saturation
        -- =====================================================================
        extra_latency                 <= 3;
        cpu_addr                      <= x"00000038";
        cpu_data                      <= x"CCCC0003";
        cpu_we                        <= '1';
        cpu_req                       <= '1';
        churn_addr                    <= x"00000010";
        churn_controls(CHURN_REQ_BIT) <= '1';
        churn_controls(CHURN_WE_BIT)  <= '0';

        wait until rising_edge(clk);
        wait until rising_edge(clk);
        wait for 1 ns;
        cpu_addr <= x"0000001C";
        cpu_we   <= '0';

        wait until rising_edge(clk);
        wait for 1 ns;
        cpu_req <= '0';

        for cycle_idx in 1 to 4 loop
            wait until rising_edge(clk);
            wait for 1 ns;
            assert churn_grant = '0' and cpu_grant = '0'
                report "T9 FAIL: FSM must not abort locked CPU read when churn_starved asserts mid-read" severity failure;
        end loop;

        wait until rising_edge(clk);
        wait for 1 ns;
        assert cpu_rvalid = '1' and cpu_rdata = x"00000007" and churn_rvalid = '0'
            report "T9 FAIL: CPU read data corrupted when starvation triggered mid-read" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        assert churn_grant = '1'
            report "T9 FAIL: Saturated starvation must grant Churn immediately once CPU read unlocks" severity failure;

        wait until rising_edge(clk);
        wait for 1 ns;
        churn_controls <= (others => '0');
        extra_latency  <= 0;

        wait until rising_edge(clk);
        wait until rising_edge(clk);
        report "PASS: Test 9 - Mid-Read Starvation & Counter Saturation";

        -- =====================================================================
        -- TEST 10: Asynchronous Mid-Transaction Reset (Verifies Tagged Re-Init)
        -- =====================================================================
        cpu_addr <= x"00000010";
        cpu_we   <= '0';
        cpu_req  <= '1';
        wait until rising_edge(clk);
        wait for 1 ns;
        assert ram_en = '1'
            report "T10 FAIL: Transaction should be active before mid-flight reset" severity failure;

        rst_n   <= '0';
        cpu_req <= '0';
        wait for 1 ns;
        assert ram_en = '0' and ram_we = '0' and cpu_grant = '0' and churn_grant = '0'
            report "T10 FAIL: Async reset did not immediately clear arbiter outputs" severity failure;
        assert cpu_rvalid = '0' and churn_rvalid = '0'
            report "T10 FAIL: Async reset did not clear read-valids" severity failure;

        wait until rising_edge(clk);
        rst_n <= '1';
        wait for 2 * CLK_PERIOD;

        -- Word 0x004 (byte addr 0x00000010) re-initializes to 0x00000004 on reset
        cpu_addr <= x"00000010";
        cpu_we   <= '0';
        cpu_req  <= '1';
        wait until rising_edge(clk);
        wait for 1 ns;
        cpu_req <= '0';
        wait until rising_edge(clk);
        wait for 1 ns;
        assert cpu_rvalid = '1' and cpu_rdata = x"00000004"
            report "T10 FAIL: Arbiter failed to operate cleanly after mid-transaction reset" severity failure;

        wait until rising_edge(clk);
        wait until rising_edge(clk);
        report "PASS: Test 10 - Mid-Transaction Reset";

        -- =====================================================================
        -- TEST 11: Fault & Error Injection
        -- =====================================================================
        -- 11a. Spurious ram_rvalid pulse while bus is idle (OWNER_NONE)
        scoreboard_en          <= false;
        inject_spurious_rvalid <= '1';
        wait for 1 ns;
        assert cpu_rvalid = '0' and churn_rvalid = '0'
            report "T11a FAIL: Demux must suppress spurious ram_rvalid while idle" severity failure;
        wait until rising_edge(clk);
        wait for 1 ns;
        inject_spurious_rvalid <= '0';
        scoreboard_en          <= true;

        -- 11b. Mid-transaction master bus corruption (out-reg isolation check)
        cpu_addr <= x"00000040"; -- word 0x010
        cpu_data <= x"CAFE1234";
        cpu_we   <= '1';
        cpu_req  <= '1';
        wait until rising_edge(clk); -- Latched into output register
        wait for 1 ns;
        -- Corrupt master inputs while ram_en = '1' is committing to RAM
        cpu_req  <= '0';
        cpu_we   <= '0';
        cpu_addr <= x"00000FFC";
        cpu_data <= x"00000000";
        wait until rising_edge(clk);
        wait until rising_edge(clk);

        -- 11c. Unaligned byte offsets (+0, +1, +2, +3) all map cleanly to word 0x010
        for byte_off in 0 to 3 loop
            cpu_addr <= std_logic_vector(to_unsigned(16#40# + byte_off, ADDR_WIDTH));
            cpu_we   <= '0';
            cpu_req  <= '1';
            wait until rising_edge(clk);
            wait for 1 ns;
            cpu_req <= '0';
            wait until rising_edge(clk);
            wait for 1 ns;
            assert cpu_rvalid = '1' and cpu_rdata = x"CAFE1234"
                report "T11c FAIL: Unaligned byte offset read failed" severity failure;
            wait until rising_edge(clk);
            wait until rising_edge(clk);
        end loop;

        -- 11d. Aborted 1-cycle request while bus is locked on a slow read
        extra_latency <= 3;
        cpu_addr      <= x"00000040";
        cpu_we        <= '0';
        cpu_req       <= '1';
        wait until rising_edge(clk); -- CPU read dispatched
        wait for 1 ns;
        cpu_req <= '0';
        -- Churn asserts req for 1 cycle and aborts before bus unlocks
        churn_addr                    <= x"00000010";
        churn_controls(CHURN_REQ_BIT) <= '1';
        churn_controls(CHURN_WE_BIT)  <= '0';
        wait until rising_edge(clk);
        wait for 1 ns;
        churn_controls <= (others => '0'); -- Aborted!

        for wait_idx in 1 to 5 loop
            wait until rising_edge(clk);
            wait for 1 ns;
            assert churn_grant = '0'
                report "T11d FAIL: Aborted Churn request received phantom grant" severity failure;
        end loop;
        extra_latency <= 0;
        wait until rising_edge(clk);
        report "PASS: Test 11 - Fault & Error Injection";

        -- =====================================================================
        -- TEST 12: 5,000-Cycle Constrained-Random Stress Fuzzing + Scoreboard
        -- =====================================================================
        cpu_pending   := false;
        churn_pending := false;

        for cyc in 1 to 5000 loop
            -- Occasional mid-burst asynchronous reset (cycles 1500, 3000, 4200)
            if cyc = 1500 or cyc = 3000 or cyc = 4200 then
                rst_n          <= '0';
                cpu_req        <= '0';
                cpu_we         <= '0';
                churn_controls <= (others => '0');
                extra_latency  <= 0;
                cpu_pending    := false;
                churn_pending  := false;
                wait until rising_edge(clk);
                wait for 1 ns;
                rst_n <= '1';
                wait until rising_edge(clk);
                wait for 1 ns;
            else
                -- Randomly vary RAM read stall latency (0 to 3 extra cycles) when idle
               if ram_en = '0' and pending_read = '0' and raw_ram_rvalid = '0' and delayed_rvalid = '0' then
                    uniform(seed1, seed2, rand_val);
                    if rand_val < 0.65 then
                        extra_latency <= 0;
                    elsif rand_val < 0.80 then
                        extra_latency <= 1;
                    elsif rand_val < 0.92 then
                        extra_latency <= 2;
                    else
                        extra_latency <= 3;
                    end if;
                end if;

                -- Drive Master 0 (CPU) randomized traffic
                if not cpu_pending then
                    uniform(seed1, seed2, rand_val);
                    if rand_val < 0.50 then
                        uniform(seed1, seed2, rand_val);
                        cpu_addr <= std_logic_vector(to_unsigned(integer(floor(rand_val * 2097152.0)), ADDR_WIDTH));
                        uniform(seed1, seed2, rand_val);
                        rand_hi := integer(floor(rand_val * 65536.0));
                        uniform(seed1, seed2, rand_val);
                        rand_lo := integer(floor(rand_val * 65536.0));
                        cpu_data <= std_logic_vector(to_unsigned(rand_hi, 16)) &
                                    std_logic_vector(to_unsigned(rand_lo, 16));
                        uniform(seed1, seed2, rand_val);
                        if rand_val < 0.50 then
                            cpu_we <= '1';
                        else
                            cpu_we <= '0';
                        end if;
                        cpu_req     <= '1';
                        cpu_pending := true;
                    else
                        cpu_req <= '0';
                        cpu_we  <= '0';
                    end if;
                else
                    -- 4% chance of master aborting an ungranted request
                    uniform(seed1, seed2, rand_val);
                    if cpu_grant = '0' and rand_val < 0.04 then
                        cpu_req     <= '0';
                        cpu_we      <= '0';
                        cpu_pending := false;
                    end if;
                end if;

                -- Drive Master 1 (Churn Engine) randomized traffic
                if not churn_pending then
                    uniform(seed1, seed2, rand_val);
                    if rand_val < 0.45 then
                        uniform(seed1, seed2, rand_val);
                        churn_addr <= std_logic_vector(to_unsigned(integer(floor(rand_val * 2097152.0)), ADDR_WIDTH));
                        uniform(seed1, seed2, rand_val);
                        rand_hi := integer(floor(rand_val * 65536.0));
                        uniform(seed1, seed2, rand_val);
                        rand_lo := integer(floor(rand_val * 65536.0));
                        churn_wdata <= std_logic_vector(to_unsigned(rand_hi, 16)) &
                                       std_logic_vector(to_unsigned(rand_lo, 16));
                        churn_controls(CHURN_REQ_BIT) <= '1';
                        uniform(seed1, seed2, rand_val);
                        if rand_val < 0.50 then
                            churn_controls(CHURN_WE_BIT) <= '1';
                        else
                            churn_controls(CHURN_WE_BIT) <= '0';
                        end if;
                        churn_pending := true;
                    else
                        churn_controls <= (others => '0');
                    end if;
                else
                    -- 4% chance of master aborting an ungranted request
                    uniform(seed1, seed2, rand_val);
                    if churn_grant = '0' and rand_val < 0.04 then
                        churn_controls <= (others => '0');
                        churn_pending  := false;
                    end if;
                end if;

                -- Sample grants right before clock edge so we know which master was accepted
                wait for 1 ns;
                cpu_was_gnt   := cpu_grant;
                churn_was_gnt := churn_grant;

                wait until rising_edge(clk);
                wait for 1 ns;

                if cpu_was_gnt = '1' then
                    cpu_req     <= '0';
                    cpu_we      <= '0';
                    cpu_pending := false;
                end if;

                if churn_was_gnt = '1' then
                    churn_controls <= (others => '0');
                    churn_pending  := false;
                end if;
            end if;
        end loop;

        -- Drain any final in-flight transaction
        cpu_req        <= '0';
        cpu_we         <= '0';
        churn_controls <= (others => '0');
        extra_latency  <= 0;
        for drain_idx in 1 to 10 loop
            wait until rising_edge(clk);
        end loop;

        report "PASS: Test 12 - 5,000-Cycle Random Fuzzing & Scoreboard (" &
               "CPU R/W=" & integer'image(cpu_rd_cnt) & "/" & integer'image(cpu_wr_cnt) &
               ", Churn R/W=" & integer'image(churn_rd_cnt) & "/" & integer'image(churn_wr_cnt) & ")";
        report "==========================================================";
        report "ALL 12 DIRECTED, FAULT-INJECTION & RANDOM TESTS PASSED!";
        report "==========================================================";

        sim_done <= true;
        wait;
    end process;

end architecture sim;