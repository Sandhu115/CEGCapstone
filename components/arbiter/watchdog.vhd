library ieee;
use ieee.std_logic_1164.all;
use work.toplevel_pkg.all;

entity watchdog is
      generic (
        starved     : NATURAL := STARVE_LIMIT  
    );
    port (
        clk : in std_logic;
        reset : in std_logic;
        churn_req : in std_logic;
        churn_grant : in std_logic;
        churn_starved : out std_logic
    );
end entity watchdog;

architecture rtl of watchdog is
    signal starve_cnt : natural range 0 to starved := 0;
begin

    process(clk, reset)
    begin
        if reset = '1' then
            starve_cnt <= 0;
        elsif rising_edge(clk) then
            if churn_grant = '1' then
                starve_cnt <= 0;
            elsif churn_req = '1' then
                if starve_cnt < starved then
                    starve_cnt <= starve_cnt + 1;
                end if;
            else
                starve_cnt <= 0;
            end if;
        end if;
    end process;

    churn_starved <= '1' when starve_cnt >= starved else '0';

end architecture rtl;