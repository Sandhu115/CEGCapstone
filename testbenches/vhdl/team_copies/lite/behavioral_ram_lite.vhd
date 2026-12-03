-- =============================================================================
-- behavioral_ram_lite.vhd  --  same entity, ports and behaviour as Ben's
-- behavioral_ram.vhd, but the memory is a process VARIABLE instead of a signal.
-- -----------------------------------------------------------------------------
-- Why: Satveer's Dec 2 arbiter testbench (a85200b) sizes the RAM to the real
-- 19-bit address (65,536 rows x 8 blocks of 32 bits). As a signal array, GHDL
-- needs over 6 GB for that (the run was killed for memory); as a variable it
-- needs about 20 MB. Same trick as testbenches/vhdl/team_copies/tb_churn_engine_lite.vhd.
--
-- Used ONLY for the arbiter test in run_all_tests.sh, compiled into its own
-- build folder; Ben's behavioral_ram.vhd and Satveer's files are not changed.
-- Behaviour is identical: async active-low reset loads every word with its
-- own address (INIT_TAGGED) or 0, 1-cycle read latency, rvalid one pulse.
-- =============================================================================
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity behavioral_ram is
    generic (
        ROW_ADDR_W  : integer := 8;
        BLK_IDX_W   : integer := 4;
        DATA_W      : integer := 512;
        INIT_TAGGED : boolean := true
    );
    port (
        clk        : in  std_logic;
        rst_n      : in  std_logic;
        ram_en     : in  std_logic;
        ram_we     : in  std_logic;
        ram_addr   : in  std_logic_vector(ROW_ADDR_W + BLK_IDX_W - 1 downto 0);
        ram_wdata  : in  std_logic_vector(DATA_W - 1 downto 0);
        ram_rdata  : out std_logic_vector(DATA_W - 1 downto 0);
        ram_rvalid : out std_logic
    );
end entity behavioral_ram;

architecture lite of behavioral_ram is
    constant ADDR_W : integer := ROW_ADDR_W + BLK_IDX_W;
    constant DEPTH  : integer := 2 ** ADDR_W;
    type ram_array_t is array (0 to DEPTH - 1) of std_logic_vector(DATA_W - 1 downto 0);
begin
    process(clk, rst_n)
        variable mem      : ram_array_t;
        variable addr_int : integer range 0 to DEPTH - 1;
        variable loaded   : boolean := false;   -- fill once per reset, not on every edge during it
    begin
        if rst_n = '0' then
            ram_rdata  <= (others => '0');
            ram_rvalid <= '0';
            if not loaded then
                for idx in 0 to DEPTH - 1 loop
                    if INIT_TAGGED then
                        mem(idx) := std_logic_vector(to_unsigned(idx, DATA_W));
                    else
                        mem(idx) := (others => '0');
                    end if;
                end loop;
                loaded := true;
            end if;
        elsif rising_edge(clk) then
            loaded := false;
            ram_rvalid <= '0';
            if ram_en = '1' then
                addr_int := to_integer(unsigned(ram_addr));
                if ram_we = '1' then
                    mem(addr_int) := ram_wdata;
                else
                    ram_rdata  <= mem(addr_int);
                    ram_rvalid <= '1';
                end if;
            end if;
        end if;
    end process;
end architecture lite;
