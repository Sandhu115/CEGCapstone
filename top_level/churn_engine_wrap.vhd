-- =============================================================================
-- churn_engine_wrap.vhd  --  one wrapper per architecture of churn_engine
-- -----------------------------------------------------------------------------
-- churn_engine.vhd declares TWO architectures of the same entity: `behavioral`,
-- written first, and `structural`, the control-path/datapath rewrite. GHDL
-- would elaborate whichever was analysed last, so the choice would depend on
-- file order rather than intent.
--
-- A VHDL configuration would name the choice, but cocotb attaches to the root
-- instance by name and GHDL still calls that instance churn_engine, so the
-- names do not line up. These wrappers give each architecture a toplevel of
-- its own instead. The ports are forwarded unchanged, so the same test module
-- drives either one without modification.
--
-- The point is to run identical stimulus against both and compare what they
-- do. A rewrite that claims to reproduce the original should be shown to.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;

entity churn_beh_top is
    port (
        clk                  : in  std_logic;
        rst_n                : in  std_logic;
        start_churn          : in  std_logic;
        gen_new_key          : out std_logic;
        curr_row_query       : out std_logic_vector(15 downto 0);
        future_row_in        : in  std_logic_vector(15 downto 0);
        lowest_unchurned_row : in  std_logic_vector(15 downto 0);
        all_rows_churned     : in  std_logic;
        flag_we              : out std_logic;
        flag_addr            : out std_logic_vector(31 downto 0);
        flag_mov             : out std_logic;
        flag_buff            : out std_logic;
        ram_blk_is_erased    : in  std_logic;
        ram_req              : out std_logic;
        ram_grant            : in  std_logic;
        ram_rvalid           : in  std_logic;
        ram_erase            : out std_logic;
        ram_address          : out std_logic_vector(31 downto 0);
        ram_data_in          : in  std_logic_vector(31 downto 0);
        ram_data_out         : out std_logic_vector(31 downto 0);
        ram_we               : out std_logic;
        ram_oe               : out std_logic;
        churn_done           : out std_logic
    );
end entity churn_beh_top;

architecture wrap of churn_beh_top is
begin
    u : entity work.churn_engine(behavioral)
        generic map (ROW_ADDR_W => 16, BLK_IDX_W => 3,
                     BLOCKS_PER_ROW => 8, DATA_W => 32)
        port map (
            clk => clk, rst_n => rst_n, start_churn => start_churn,
            gen_new_key => gen_new_key,
            curr_row_query => curr_row_query, future_row_in => future_row_in,
            lowest_unchurned_row => lowest_unchurned_row,
            all_rows_churned => all_rows_churned,
            flag_we => flag_we, flag_addr => flag_addr,
            flag_mov => flag_mov, flag_buff => flag_buff,
            ram_blk_is_erased => ram_blk_is_erased,
            ram_req => ram_req, ram_grant => ram_grant,
            ram_rvalid => ram_rvalid, ram_erase => ram_erase,
            ram_address => ram_address, ram_data_in => ram_data_in,
            ram_data_out => ram_data_out, ram_we => ram_we, ram_oe => ram_oe,
            churn_done => churn_done
        );
end architecture wrap;


library ieee;
use ieee.std_logic_1164.all;

entity churn_str_top is
    port (
        clk                  : in  std_logic;
        rst_n                : in  std_logic;
        start_churn          : in  std_logic;
        gen_new_key          : out std_logic;
        curr_row_query       : out std_logic_vector(15 downto 0);
        future_row_in        : in  std_logic_vector(15 downto 0);
        lowest_unchurned_row : in  std_logic_vector(15 downto 0);
        all_rows_churned     : in  std_logic;
        flag_we              : out std_logic;
        flag_addr            : out std_logic_vector(31 downto 0);
        flag_mov             : out std_logic;
        flag_buff            : out std_logic;
        ram_blk_is_erased    : in  std_logic;
        ram_req              : out std_logic;
        ram_grant            : in  std_logic;
        ram_rvalid           : in  std_logic;
        ram_erase            : out std_logic;
        ram_address          : out std_logic_vector(31 downto 0);
        ram_data_in          : in  std_logic_vector(31 downto 0);
        ram_data_out         : out std_logic_vector(31 downto 0);
        ram_we               : out std_logic;
        ram_oe               : out std_logic;
        churn_done           : out std_logic
    );
end entity churn_str_top;

architecture wrap of churn_str_top is
begin
    u : entity work.churn_engine(structural)
        generic map (ROW_ADDR_W => 16, BLK_IDX_W => 3,
                     BLOCKS_PER_ROW => 8, DATA_W => 32)
        port map (
            clk => clk, rst_n => rst_n, start_churn => start_churn,
            gen_new_key => gen_new_key,
            curr_row_query => curr_row_query, future_row_in => future_row_in,
            lowest_unchurned_row => lowest_unchurned_row,
            all_rows_churned => all_rows_churned,
            flag_we => flag_we, flag_addr => flag_addr,
            flag_mov => flag_mov, flag_buff => flag_buff,
            ram_blk_is_erased => ram_blk_is_erased,
            ram_req => ram_req, ram_grant => ram_grant,
            ram_rvalid => ram_rvalid, ram_erase => ram_erase,
            ram_address => ram_address, ram_data_in => ram_data_in,
            ram_data_out => ram_data_out, ram_we => ram_we, ram_oe => ram_oe,
            churn_done => churn_done
        );
end architecture wrap;
