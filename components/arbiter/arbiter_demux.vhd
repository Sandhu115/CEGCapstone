library ieee;
use ieee.std_logic_1164.all;
use work.toplevel_pkg.all;

entity arbiter_demux is 
    port(
-- 1. Control input from Priority & Lock Control FSM (Component 2)
        active_owner : in  arbiter_owner_t;

        -- 2. Return inputs from RAM
        ram_dout     : in  std_logic_vector(DATA_WIDTH - 1 downto 0);
        ram_outvalid : in  std_logic;

        -- 3. Master 0 outputs to CPU
        cpu_rdata    : out std_logic_vector(DATA_WIDTH - 1 downto 0);
        cpu_rvalid   : out std_logic;

        -- 4. Master 1 outputs to Churn Engine
        churn_rdata  : out std_logic_vector(DATA_WIDTH - 1 downto 0);
        churn_rvalid : out std_logic
    );
end entity arbiter_demux;
architecture rtl of arbiter_demux is
begin

    -- Direct 32-bit read data fanout to both masters
    cpu_rdata   <= ram_dout;
    churn_rdata <= ram_dout;

    -- Gate OutValid so only the active bus owner receives the valid pulse
    cpu_rvalid   <= ram_outvalid when (active_owner = OWNER_CPU)   else '0';
    churn_rvalid <= ram_outvalid when (active_owner = OWNER_CHURN) else '0';

end architecture rtl;