-- =============================================================================
-- tb_amtd_system.vhd  --  end-to-end tests of the whole AMTD controller (Dec 1)
-- -----------------------------------------------------------------------------
-- KAN-49 / KAN-65. A program writes every block, the real Churn Engine moves
-- every block to its new-key place through the real Arbiter while the program
-- keeps reading and writing, then every block is read back.
--
--   DI-01  every block written, 2,000 read back before any churn
--   CE-02  random reads and writes DURING the churn; a scoreboard keeps the
--          last value written to every logical block; every read must match
--   CE-05  directed: whenever the engine asks to read a block, the program
--          writes (or reads) that same block at once (the race a churn has
--          to survive)
--   CE-03  the churn finishes (churn_done) and EVERY block reads back its last
--          written value through the new key
--   CE-04  measured: how long program accesses waited during the churn
--
-- Generics: BLOCKS_PER_ROW 8 = the full design (524,288 blocks, several
-- minutes); 2 = quick run (131,072 blocks). HAZARD_GUARD false shows the lost
-- write described in amtd_system_top.vhd. TRACE_FILE (optional) writes a
-- progress trace for the demo page.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.textio.all;

entity tb_amtd_system is
    generic (
        BLOCKS_PER_ROW : positive := 2;
        BLK_IDX_W      : positive := 1;
        HAZARD_GUARD   : boolean  := false;
        ENGINE_BEHAV   : boolean  := false;
        DIRECTED       : boolean  := true;     -- CE-05 same-block accesses
        READ_PERCENT   : natural  := 60;       -- program mix during the churn
        MAX_IDLE       : natural  := 2;        -- idle cycles between program accesses (0..MAX_IDLE)
        TRACE_FILE     : string   := "";       -- e.g. "results/churn_trace.js" (for misc/demo/visualizer/churn.html)
        TRACE_EVERY    : positive := 2000;     -- cycles between trace lines
        SEED           : positive := 20261207;
        DEBUG_CYCLES   : natural  := 0;
        DIAGRAM_RAM    : boolean  := false;
        DIAGRAM_BUFF   : boolean  := false;
        FLAG_RTL       : boolean  := true      -- Dec 3: Brenden's flag_table + churn_flag_bridge (false: behavioural model)
    );
end entity tb_amtd_system;

architecture sim of tb_amtd_system is
    constant CLK_PERIOD : time    := 10 ns;
    constant NROWS      : natural := 2 ** 16;
    constant NW         : natural := NROWS * BLOCKS_PER_ROW;
    function engine_name_f return string is
    begin
        if ENGINE_BEHAV then return "behavioural"; else return "structural"; end if;
    end function;
    constant ENGINE_NAME : string := engine_name_f;

    signal clk, rst_n           : std_logic := '0';
    signal key_init, start_churn: std_logic := '0';
    signal churn_done           : std_logic;
    signal cpu_start, cpu_we    : std_logic := '0';
    signal cpu_row              : std_logic_vector(15 downto 0) := (others => '0');
    signal cpu_blk              : std_logic_vector(BLK_IDX_W - 1 downto 0) := (others => '0');
    signal cpu_wdata            : std_logic_vector(31 downto 0) := (others => '0');
    signal cpu_done             : std_logic;
    signal cpu_rdata            : std_logic_vector(31 downto 0);
    signal old_key, new_key     : std_logic_vector(55 downto 0);
    signal churn_active         : std_logic;
    signal rows_done            : natural;
    signal cpu_waiting, cpu_grant, churn_grant, churn_req_rd : std_logic;
    signal cpu_phys_row, churn_log_row : std_logic_vector(15 downto 0);
    signal churn_blk            : std_logic_vector(BLK_IDX_W - 1 downto 0);
    signal hazard_hits, after_rd_grants : natural;
    signal buff_reads           : natural;
    signal row_done_p           : std_logic;
    signal row_idx              : natural;
    -- results shared with the trace writer
    signal t_churn_s, n_reads_s, n_writes_s, n_dir_s, n_bad_s, max_lat_s, mean_lat_s : natural := 0;
    signal fill_cycles_s, churn_cycles_s, ce03_bad_s, total_cycles_s : natural := 0;
    signal base_cpu_g, base_churn_g, base_waits : natural := 0;   -- counter values when the churn starts
    signal churn_cpu_g, churn_churn_g : natural := 0;              -- grants during the churn
    signal sim_done             : boolean := false;
    signal cycle                : natural := 0;

    -- counters shared with the trace process
    signal n_cpu_ops, n_cpu_waits, n_churn_grants, n_cpu_grants : natural := 0;
    signal phase                : string(1 to 6) := "reset ";
begin
    clk <= not clk after CLK_PERIOD / 2 when not sim_done else '0';

    dut : entity work.amtd_system_top
        generic map (BLOCKS_PER_ROW => BLOCKS_PER_ROW, BLK_IDX_W => BLK_IDX_W, HAZARD_GUARD => HAZARD_GUARD,
                     ENGINE_BEHAV => ENGINE_BEHAV, DEBUG_CYCLES => DEBUG_CYCLES,
                     DIAGRAM_RAM => DIAGRAM_RAM, DIAGRAM_BUFF => DIAGRAM_BUFF, FLAG_RTL => FLAG_RTL)
        port map (
            clk => clk, rst_n => rst_n, key_init => key_init, start_churn => start_churn, churn_done => churn_done,
            cpu_start => cpu_start, cpu_we => cpu_we, cpu_row => cpu_row, cpu_blk => cpu_blk,
            cpu_wdata => cpu_wdata, cpu_done => cpu_done, cpu_rdata => cpu_rdata,
            obs_old_key => old_key, obs_new_key => new_key, obs_churn_active => churn_active,
            obs_rows_done => rows_done, obs_cpu_waiting => cpu_waiting, obs_cpu_grant => cpu_grant,
            obs_churn_grant => churn_grant, obs_cpu_phys_row => cpu_phys_row,
            obs_churn_req_rd => churn_req_rd, obs_churn_log_row => churn_log_row, obs_churn_blk => churn_blk,
            obs_row_done => row_done_p, obs_row_idx => row_idx,
            obs_hazard_hits => hazard_hits, obs_after_rd_grants => after_rd_grants,
            obs_buff_reads => buff_reads
        );

    -- cycle counter + grant counters
    process (clk)
    begin
        if rising_edge(clk) then
            cycle <= cycle + 1;
            if cpu_grant = '1' then n_cpu_grants <= n_cpu_grants + 1; end if;
            if churn_grant = '1' then n_churn_grants <= n_churn_grants + 1; end if;
            if cpu_waiting = '1' then n_cpu_waits <= n_cpu_waits + 1; end if;
        end if;
    end process;

    -- churn trace for the demo page (visualizer/churn.html): a JavaScript file
    g_trace : if TRACE_FILE'length > 0 generate
        process
            file f : text;
            variable l : line;
            type nat_arr is array (0 to NROWS - 1) of integer;
            variable row_cycle : nat_arr := (others => -1);
            variable first : boolean := true;
            function q(x : string) return string is begin return '"' & x & '"'; end function;
        begin
            file_open(f, TRACE_FILE, write_mode);
            write(l, string'("window.AMTD_CHURN={""made"":""__MADE__"",""rows"":") & integer'image(NROWS) &
                     ",""blocksPerRow"":" & integer'image(BLOCKS_PER_ROW) & ",""every"":" & integer'image(TRACE_EVERY) &
                     ",""engine"":" & q(ENGINE_NAME) & ",""samples"":[");
            writeline(f, l);
            loop
                wait until rising_edge(clk);
                if phase = "churn " then
                    if row_done_p = '1' then
                        row_cycle(row_idx) := cycle - t_churn_s;
                    end if;
                    if (cycle - t_churn_s) mod TRACE_EVERY = 0 then
                        if not first then write(l, string'(",")); end if;
                        first := false;
                        write(l, "[" & integer'image(cycle - t_churn_s) & "," & integer'image(rows_done) & "," &
                                 integer'image(n_cpu_ops) & "," & integer'image(n_cpu_grants - base_cpu_g) & "," &
                                 integer'image(n_churn_grants - base_churn_g) & "," & integer'image(n_cpu_waits - base_waits) & "," &
                                 integer'image(n_bad_s) & "]");
                        writeline(f, l);
                    end if;
                end if;
                exit when phase = "done  ";
            end loop;
            write(l, string'("],""rowDone"":["));
            for r in 0 to NROWS - 1 loop
                write(l, integer'image(row_cycle(r)));
                if r /= NROWS - 1 then write(l, string'(",")); end if;
                if r mod 32 = 31 then writeline(f, l); end if;
            end loop;
            writeline(f, l);
            write(l, "],""keys"":{""old"":" & q(to_hstring(old_key)) & ",""new"":" & q(to_hstring(new_key)) & "}," &
                     """summary"":{""fillCycles"":" & integer'image(fill_cycles_s) &
                     ",""churnCycles"":" & integer'image(churn_cycles_s) &
                     ",""reads"":" & integer'image(n_reads_s) & ",""writes"":" & integer'image(n_writes_s) &
                     ",""directed"":" & integer'image(n_dir_s) & ",""wrongReads"":" & integer'image(n_bad_s) &
                     ",""meanWait"":" & integer'image(mean_lat_s) & ",""maxWait"":" & integer'image(max_lat_s) &
                     ",""cpuGrants"":" & integer'image(churn_cpu_g) & ",""churnGrants"":" & integer'image(churn_churn_g) &
                     ",""verifyMismatches"":" & integer'image(ce03_bad_s) & ",""rowsMoved"":" & integer'image(rows_done) &
                     ",""totalCycles"":" & integer'image(total_cycles_s) & "}};");
            writeline(f, l);
            file_close(f);
            wait;
        end process;
    end generate;

    stim : process
        type word_arr is array (0 to NW - 1) of std_logic_vector(31 downto 0);
        variable shadow : word_arr;                 -- last value written to each logical block
        variable s1, s2 : positive := SEED;
        variable s1b, s2b : positive;
        variable rnd    : real;
        variable w, row, blk : natural;
        variable got    : std_logic_vector(31 downto 0);
        variable t0, lat, max_lat, sum_lat, n_lat : natural := 0;
        variable mism, rd_n, wr_n, dir_n, dir_wr_n : natural := 0;
        variable fill_cycles, churn_cycles, t_churn : natural := 0;
        variable wr_counter : natural := 0;
        variable di_bad, ce02_bad, ce03_bad : natural := 0;
        variable lat_hist : natural := 0;          -- accesses that waited > 20 cycles
        variable do_read, directed_hit : boolean;

        function tag0(word : natural) return std_logic_vector is
        begin
            return x"C" & "000000000" & std_logic_vector(to_unsigned(word, 19));
        end function;

        procedure randint(variable x : out natural; n : natural) is
        begin
            uniform(s1, s2, rnd);
            x := natural(floor(rnd * real(n))) mod n;
        end procedure;

        procedure access_block(we : std_logic; r : natural; b : natural; data : std_logic_vector(31 downto 0);
                               variable rd : out std_logic_vector(31 downto 0); variable cyc : out natural) is
            variable start : natural;
        begin
            cpu_we    <= we;
            cpu_row   <= std_logic_vector(to_unsigned(r, 16));
            cpu_blk   <= std_logic_vector(to_unsigned(b, BLK_IDX_W));
            cpu_wdata <= data;
            cpu_start <= '1';
            start := cycle;
            wait until rising_edge(clk);
            cpu_start <= '0';
            loop
                wait until rising_edge(clk);
                exit when cpu_done = '1';
            end loop;
            rd  := cpu_rdata;
            cyc := cycle - start;
        end procedure;

        procedure check_read(r : natural; b : natural; label_s : string; variable bad : inout natural) is
            variable d : std_logic_vector(31 downto 0);
            variable c : natural;
        begin
            access_block('0', r, b, x"00000000", d, c);
            if d /= shadow(r * BLOCKS_PER_ROW + b) then
                bad := bad + 1;
                if bad <= 8 then
                    report label_s & " MISMATCH: logical row " & integer'image(r) & " block " & integer'image(b) &
                           " read 0x" & to_hstring(d) & ", last written 0x" & to_hstring(shadow(r * BLOCKS_PER_ROW + b)) &
                           " (cycle " & integer'image(cycle) & ")" severity error;
                end if;
            end if;
        end procedure;

        variable dummy : std_logic_vector(31 downto 0);
        variable c     : natural;
    begin
        report "AMTD system test: " & integer'image(NROWS) & " rows x " & integer'image(BLOCKS_PER_ROW) &
               " blocks = " & integer'image(NW) & " blocks; engine " & ENGINE_NAME & ", HAZARD_GUARD=" & boolean'image(HAZARD_GUARD) &
               ", DIRECTED=" & boolean'image(DIRECTED);
        rst_n <= '0';
        for i in 1 to 5 loop wait until rising_edge(clk); end loop;
        rst_n <= '1';
        wait until rising_edge(clk);

        -- first key (the layout the program writes into)
        key_init <= '1'; wait until rising_edge(clk); key_init <= '0';
        for i in 1 to 4 loop wait until rising_edge(clk); end loop;
        report "Initial key: 0x" & to_hstring(new_key);

        ------------------------------------------------------------ DI-01: fill + sample check
        phase <= "fill  ";
        t0 := cycle;
        for r in 0 to NROWS - 1 loop
            for b in 0 to BLOCKS_PER_ROW - 1 loop
                w := r * BLOCKS_PER_ROW + b;
                shadow(w) := tag0(w);
                access_block('1', r, b, shadow(w), dummy, c);
            end loop;
        end loop;
        fill_cycles := cycle - t0;
        for i in 1 to 2000 loop
            randint(row, NROWS); randint(blk, BLOCKS_PER_ROW);
            check_read(row, blk, "DI-01", di_bad);
        end loop;
        report "DI-01: " & integer'image(NW) & " blocks written in " & integer'image(fill_cycles) &
               " cycles; 2,000 random read-backs, mismatches = " & integer'image(di_bad);

        ------------------------------------------------------------ CE-02 / CE-05: traffic during the churn
        phase <= "churn ";
        start_churn <= '1';
        t_churn := cycle;
        t_churn_s <= cycle;
        base_cpu_g <= n_cpu_grants; base_churn_g <= n_churn_grants; base_waits <= n_cpu_waits;
        report "Churn started at cycle " & integer'image(cycle) & " (" & time'image(now) & ")";
        while churn_done /= '1' loop
            directed_hit := false;
            if DIRECTED and churn_req_rd = '1' and churn_active = '1' then
                -- the engine is about to take this block: hit it now
                row := to_integer(unsigned(churn_log_row));
                blk := to_integer(unsigned(churn_blk));
                directed_hit := true;
                dir_n := dir_n + 1;
                randint(w, 2);
                do_read := (w = 0);
            else
                randint(row, NROWS); randint(blk, BLOCKS_PER_ROW);
                randint(w, 100);
                do_read := (w < READ_PERCENT);
            end if;
            w := row * BLOCKS_PER_ROW + blk;
            if do_read then
                rd_n := rd_n + 1;
                access_block('0', row, blk, x"00000000", got, lat);
                if got /= shadow(w) then
                    ce02_bad := ce02_bad + 1;
                    if ce02_bad <= 8 then
                        report "CE-02 MISMATCH during churn: logical row " & integer'image(row) & " block " &
                               integer'image(blk) & " read 0x" & to_hstring(got) & ", last written 0x" &
                               to_hstring(shadow(w)) & " (cycle " & integer'image(cycle) & ", directed=" &
                               boolean'image(directed_hit) & ")" severity error;
                    end if;
                end if;
            else
                wr_n := wr_n + 1;
                if directed_hit then dir_wr_n := dir_wr_n + 1; end if;
                wr_counter := wr_counter + 1;
                shadow(w) := x"D" & std_logic_vector(to_unsigned(wr_counter mod 2 ** 28, 28));
                access_block('1', row, blk, shadow(w), dummy, lat);
            end if;
            n_cpu_ops <= rd_n + wr_n;
            n_bad_s   <= ce02_bad;
            sum_lat := sum_lat + lat; n_lat := n_lat + 1;
            if lat > max_lat then max_lat := lat; end if;
            if lat > 20 then lat_hist := lat_hist + 1; end if;
            randint(w, MAX_IDLE + 1);
            for i in 1 to w loop wait until rising_edge(clk); end loop;
        end loop;
        churn_cycles := cycle - t_churn;
        start_churn <= '0';
        fill_cycles_s <= fill_cycles; churn_cycles_s <= churn_cycles; n_reads_s <= rd_n; n_writes_s <= wr_n;
        n_dir_s <= dir_n; max_lat_s <= max_lat; mean_lat_s <= sum_lat / maximum(n_lat, 1);
        churn_cpu_g <= n_cpu_grants - base_cpu_g; churn_churn_g <= n_churn_grants - base_churn_g;
        report "CE-02: churn finished in " & integer'image(churn_cycles) & " cycles with " &
               integer'image(rd_n + wr_n) & " program accesses during it (" & integer'image(rd_n) & " reads, " &
               integer'image(wr_n) & " writes); read mismatches = " & integer'image(ce02_bad);
        report "CE-05: " & integer'image(dir_n) & " accesses aimed at the block the engine was reading (" &
               integer'image(dir_wr_n) & " writes); program grants in the cycle after a churn read returned: " &
               integer'image(after_rd_grants) & ", of them writes to the block just read: " & integer'image(hazard_hits);
        report "CE-04: program access latency during the churn: mean " &
               integer'image(sum_lat / maximum(n_lat, 1)) & " cycles, max " & integer'image(max_lat) &
               " cycles; " & integer'image(lat_hist) & " accesses waited > 20 cycles; Arbiter grants during the churn: program " &
               integer'image(n_cpu_grants - base_cpu_g) & ", churn " & integer'image(n_churn_grants - base_churn_g);
        if DIAGRAM_BUFF then
            report "DIAGRAM-BUFF: " & integer'image(buff_reads) & " program reads were answered from the engine's write data (Buff = 1)";
        end if;
        report "Keys after the churn: old 0x" & to_hstring(old_key) & ", new 0x" & to_hstring(new_key) &
               "; rows moved " & integer'image(rows_done);

        ------------------------------------------------------------ CE-03: every block, after the churn
        phase <= "verify";
        for r in 0 to NROWS - 1 loop
            for b in 0 to BLOCKS_PER_ROW - 1 loop
                check_read(r, b, "CE-03", ce03_bad);
            end loop;
        end loop;
        report "CE-03: all " & integer'image(NW) & " blocks read back after the churn, mismatches = " &
               integer'image(ce03_bad) & "; rows moved = " & integer'image(rows_done) & " of " & integer'image(NROWS);

        if di_bad = 0 and ce02_bad = 0 and ce03_bad = 0 and rows_done = NROWS then
            report "SYSTEM PASS: DI-01, CE-02, CE-03, CE-05 (" & integer'image(cycle) & " cycles)";
        else
            report "SYSTEM FAIL: DI-01 " & integer'image(di_bad) & ", CE-02 " & integer'image(ce02_bad) &
                   ", CE-03 " & integer'image(ce03_bad) & " mismatches; rows moved " & integer'image(rows_done)
                   severity error;
        end if;
        ce03_bad_s <= ce03_bad; total_cycles_s <= cycle;
        wait until rising_edge(clk);
        phase <= "done  ";
        for i in 1 to 3 loop wait until rising_edge(clk); end loop;
        sim_done <= true;
        wait;
    end process;
end architecture sim;
