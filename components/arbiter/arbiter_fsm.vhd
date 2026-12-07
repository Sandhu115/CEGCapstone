library ieee;
use ieee.std_logic_1164.all;
use work.toplevel_pkg.all;


entity arbiter_fsm is
    port (
        clk : in std_logic;
        reset : in std_logic;
        cpu_req : in std_logic;
        cpu_we : in std_logic;
        churn_req : in std_logic;
        churn_we : in std_logic;
        ram_ready : in std_logic := '1';
        ram_outvalid : in std_logic;
        churn_starved : in std_logic;
        mux_sel : out std_logic;
        cpu_grant : out std_logic;
        churn_grant : out std_logic;
        dispatch_en : out std_logic;
        active_owner : out arbiter_owner_t
        );
end entity arbiter_fsm;

architecture rtl of arbiter_fsm is
   signal state : arbiter_state_t := ARB_IDLE;
   signal next_state : arbiter_state_t := ARB_IDLE;
   signal active_we : std_logic := '0';
   signal next_active_we : std_logic := '0';
begin
    process(clk,reset)
        begin
            if reset = '1' then
                state <= ARB_IDLE;
                active_we <= '0';
            elsif rising_edge(clk) then 
                state <= next_state;
                active_we <= next_active_we;
            end if;
    end process;
    process(state,active_we,cpu_req,cpu_we,churn_req,churn_we,ram_ready,ram_outvalid,churn_starved)
        begin
        next_state     <= state;
        next_active_we <= active_we;
        mux_sel        <= MUX_SEL_CPU;
        cpu_grant      <= '0';
        churn_grant    <= '0';
        dispatch_en    <= '0';
        active_owner   <= OWNER_NONE;

        case state is
            when ARB_IDLE | ARB_CHECK_PRIORITY =>
                if cpu_req = '1' and churn_req = '1' then
                    if churn_starved = '1' then
                        mux_sel        <= MUX_SEL_CHURN;
                        churn_grant    <= '1';
                        dispatch_en    <= '1';
                        next_active_we <= churn_we;
                        next_state     <= ARB_CHURN_GRANT;
                    else
                        mux_sel        <= MUX_SEL_CPU;
                        cpu_grant      <= '1';
                        dispatch_en    <= '1';
                        next_active_we <= cpu_we;
                        next_state     <= ARB_CPU_GRANT;
                    end if;
                elsif cpu_req = '1' then
                    mux_sel        <= MUX_SEL_CPU;
                    cpu_grant      <= '1';
                    dispatch_en    <= '1';
                    next_active_we <= cpu_we;
                    next_state     <= ARB_CPU_GRANT;
                elsif churn_req = '1' then
                    mux_sel        <= MUX_SEL_CHURN;
                    churn_grant    <= '1';
                    dispatch_en    <= '1';
                    next_active_we <= churn_we;
                    next_state     <= ARB_CHURN_GRANT;
                else
                    next_state <= ARB_IDLE;
                end if;

            when ARB_CPU_GRANT =>
                mux_sel      <= MUX_SEL_CPU;
                active_owner <= OWNER_CPU;
                if (active_we = '1' and ram_ready = '1') or ram_outvalid = '1' then
                    next_state <= ARB_CHECK_PRIORITY;
                end if;

            when ARB_CHURN_GRANT =>
                mux_sel      <= MUX_SEL_CHURN;
                active_owner <= OWNER_CHURN;
                if (active_we = '1' and ram_ready = '1') or ram_outvalid = '1' then
                    next_state <= ARB_CHECK_PRIORITY;
                end if;

            when others =>
                next_state <= ARB_IDLE;
        end case;
    end process;
end architecture rtl;