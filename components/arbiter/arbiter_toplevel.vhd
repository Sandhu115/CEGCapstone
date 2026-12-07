library ieee;
use ieee.std_logic_1164.all;
use work.toplevel_pkg.all;

entity arbiter_toplevel is
    generic (
        STARVE_THRESH : natural := STARVE_LIMIT
    );
    port (
        clk            : in  std_logic;
        rst_n          : in  std_logic;

        -- Master 0: CPU Interface
        cpu_addr       : in  std_logic_vector(ADDR_WIDTH - 1 downto 0);
        cpu_data       : in  std_logic_vector(DATA_WIDTH - 1 downto 0);
        cpu_req        : in  std_logic;
        cpu_we         : in  std_logic;
        cpu_rdata      : out std_logic_vector(DATA_WIDTH - 1 downto 0);
        cpu_rvalid     : out std_logic;
        cpu_grant      : out std_logic;

        -- Master 1: Churn Engine Interface
        churn_addr     : in  std_logic_vector(ADDR_WIDTH - 1 downto 0);
        churn_wdata    : in  std_logic_vector(DATA_WIDTH - 1 downto 0);
        churn_controls : in  std_logic_vector(CHURN_CTRL_WIDTH - 1 downto 0);
        churn_rdata    : out std_logic_vector(DATA_WIDTH - 1 downto 0);
        churn_rvalid   : out std_logic;
        churn_grant    : out std_logic;

        -- Slave Interface: RAM
        ram_en         : out std_logic;
        ram_we         : out std_logic;
        ram_addr       : out std_logic_vector(RAM_ADDR_WIDTH - 1 downto 0);
        ram_wdata      : out std_logic_vector(DATA_WIDTH - 1 downto 0);
        ram_ready      : in  std_logic := '1';
        ram_rdata      : in  std_logic_vector(DATA_WIDTH - 1 downto 0);
        ram_rvalid     : in  std_logic
    );
end entity arbiter_toplevel;

architecture structural of arbiter_toplevel is

    -- Internal active-high reset & unpacked Churn control wires
    signal reset_s         : std_logic;
    signal churn_req_s     : std_logic;
    signal churn_we_s      : std_logic;

    -- Inter-component control & status handshakes
    signal churn_starved_s : std_logic;
    signal churn_grant_s   : std_logic;
    signal mux_sel_s       : std_logic;
    signal dispatch_en_s   : std_logic;
    signal active_owner_s  : arbiter_owner_t;

    -- Muxed command path between Component 3 and Component 4
    signal mux_addr_s      : std_logic_vector(RAM_ADDR_WIDTH - 1 downto 0);
    signal mux_wdata_s     : std_logic_vector(DATA_WIDTH - 1 downto 0);
    signal mux_we_s        : std_logic;

begin

    -- Concurrent signal conditioning and fanout
    reset_s     <= not rst_n;
    churn_req_s <= churn_controls(CHURN_REQ_BIT);
    churn_we_s  <= churn_controls(CHURN_WE_BIT);
    churn_grant <= churn_grant_s;

    -- Component 1: Starvation Watchdog
    u_watchdog : entity work.watchdog
        generic map (
            starved => STARVE_THRESH
        )
        port map (
            clk           => clk,
            reset         => reset_s,
            churn_req     => churn_req_s,
            churn_grant   => churn_grant_s,
            churn_starved => churn_starved_s
        );

    -- Component 2: Priority & Lock Control FSM
    u_fsm : entity work.arbiter_fsm
        port map (
            clk           => clk,
            reset         => reset_s,
            cpu_req       => cpu_req,
            cpu_we        => cpu_we,
            churn_req     => churn_req_s,
            churn_we      => churn_we_s,
            ram_ready     => ram_ready,
            ram_outvalid  => ram_rvalid,
            churn_starved => churn_starved_s,
            mux_sel       => mux_sel_s,
            cpu_grant     => cpu_grant,
            churn_grant   => churn_grant_s,
            dispatch_en   => dispatch_en_s,
            active_owner  => active_owner_s
        );

    -- Component 3: 2-to-1 Command Bus Mux
    u_bus_mux : entity work.arbiter_bus_mux
        port map (
            mux_sel        => mux_sel_s,
            cpu_addr       => cpu_addr,
            cpu_data       => cpu_data,
            cpu_we         => cpu_we,
            churn_addr     => churn_addr,
            churn_wdata    => churn_wdata,
            churn_controls => churn_controls,
            mux_addr       => mux_addr_s,
            mux_wdata      => mux_wdata_s,
            mux_we         => mux_we_s
        );

    -- Component 4: Output Register Bank
    u_out_reg : entity work.arbiter_outregister
        port map (
            clk         => clk,
            reset       => reset_s,
            dispatch_en => dispatch_en_s,
            ram_ready   => ram_ready,
            mux_addr    => mux_addr_s,
            mux_wdata   => mux_wdata_s,
            mux_we      => mux_we_s,
            ram_addr    => ram_addr,
            ram_din     => ram_wdata,
            ram_we      => ram_we,
            ram_en      => ram_en
        );

    -- Component 5: 1-to-2 Read-Valid Demux
    u_demux : entity work.arbiter_demux
        port map (
            active_owner => active_owner_s,
            ram_dout     => ram_rdata,
            ram_outvalid => ram_rvalid,
            cpu_rdata    => cpu_rdata,
            cpu_rvalid   => cpu_rvalid,
            churn_rdata  => churn_rdata,
            churn_rvalid => churn_rvalid
        );

end architecture structural;