library ieee;
use ieee.std_logic_1164.all;
use work.toplevel_pkg.all;

entity arbiter_outregister is
port (
    clk : in std_logic;
    reset : in std_logic;
    dispatch_en : in std_logic;
    ram_ready : in std_logic := '1';
    mux_addr : in std_logic_vector(RAM_ADDR_WIDTH - 1 DOWNTO 0);
    mux_wdata : in std_logic_vector(DATA_WIDTH - 1 DOWNTO 0);
    mux_we : in std_logic;
    ram_addr : out std_logic_vector(RAM_ADDR_WIDTH - 1 DOWNTO 0);
    ram_din : out std_logic_vector(DATA_WIDTH - 1 DOWNTO 0);
    ram_we : out std_logic;
    ram_en : out std_logic
);
end entity arbiter_outregister;

architecture rtl of arbiter_outregister is
    begin
        process(clk,reset)
        begin
            if reset = '1' then
                ram_addr <= (others => '0');
                ram_din <= (others => '0');
                ram_we <= '0';
                ram_en <= '0';
            elsif rising_edge(clk) then
                if dispatch_en = '1' then 
                    ram_addr <= mux_addr;
                    ram_din <= mux_wdata;
                    ram_we <= mux_we;
                    ram_en <= '1';
                elsif ram_ready = '1' then
                    ram_we <= '0';
                    ram_en <= '0';
                end if;
            end if;
    end process;
end rtl;