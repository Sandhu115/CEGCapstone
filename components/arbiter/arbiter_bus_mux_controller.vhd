library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.toplevel_pkg.all;

entity arbiter_bus_mux is
    port (
        -- Control select from FSM (Component 2)
        mux_sel        : in  std_logic;

        -- Master 0: CPU Inputs
        cpu_addr       : in  std_logic_vector(ADDR_WIDTH - 1 downto 0);
        cpu_data       : in  std_logic_vector(DATA_WIDTH - 1 downto 0);
        cpu_we         : in  std_logic;

        -- Master 1: Churn Engine Inputs
        churn_addr     : in  std_logic_vector(ADDR_WIDTH - 1 downto 0);
        churn_wdata    : in  std_logic_vector(DATA_WIDTH - 1 downto 0);
        churn_controls : in  std_logic_vector(CHURN_CTRL_WIDTH - 1 downto 0);

        -- Unified Outputs to Output Register Bank (Component 4)
        mux_addr       : out std_logic_vector(RAM_ADDR_WIDTH - 1 downto 0);
        mux_wdata      : out std_logic_vector(DATA_WIDTH - 1 downto 0);
        mux_we         : out std_logic
    );
end entity arbiter_bus_mux;

architecture rtl of arbiter_bus_mux is
begin

    -- Select winning master and slice 32-bit byte address to 12-bit RAM word address
    mux_addr <= churn_addr(ADDR_MSB downto ADDR_LSB) when (mux_sel = MUX_SEL_CHURN) else
                cpu_addr(ADDR_MSB downto ADDR_LSB);

    -- Select 32-bit write data payload
    mux_wdata <= churn_wdata when (mux_sel = MUX_SEL_CHURN) else
                 cpu_data;

    -- Select 1-bit write enable
    mux_we <= churn_controls(CHURN_WE_BIT) when (mux_sel = MUX_SEL_CHURN) else
              cpu_we;

end architecture rtl;