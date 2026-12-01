library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity churn_engine_controlpath is
    port (
        clk               : in  std_logic;
        rst_n             : in  std_logic;

        -- External & Datapath Status Inputs
        start_churn       : in  std_logic;
        all_rows_churned  : in  std_logic;
        lowest_is_zero    : in  std_logic;
        ram_grant         : in  std_logic;
        ram_rvalid        : in  std_logic;
        ram_blk_is_erased : in  std_logic;
        i_is_max          : in  std_logic;
        row_buf_valid_i   : in  std_logic;
        both_buf_empty    : in  std_logic;

        -- External Handshake & Control Outputs
        gen_key           : out std_logic;
        key_promote       : out std_logic;
        flag_clr          : out std_logic;
        churn_done        : out std_logic;
        ram_req           : out std_logic;
        ram_we            : out std_logic;
        ram_erase         : out std_logic;
        flag_we           : out std_logic;
        flag_set_churned  : out std_logic;
        flag_set_erased   : out std_logic;

        -- Datapath Control Outputs
        i_clr             : out std_logic;
        i_inc             : out std_logic;
        blk_buf_ld        : out std_logic;
        blk_src_sel       : out std_logic; -- '0' = RAM, '1' = row_buffer(i)
        blk_row_sel       : out std_logic; -- '0' = lowest_unchurned_row, '1' = row_buf_row(i)
        blk_vld_set       : out std_logic;
        blk_vld_clr       : out std_logic;
        row_buf_we        : out std_logic;
        row_vld_set       : out std_logic;
        row_vld_clr       : out std_logic;
        row_buf_row_ld    : out std_logic;
        addr_sel          : out std_logic; -- '0' = lowest_unchurned_row, '1' = future_row_in
        flag_addr_sel     : out std_logic  -- '0' = lowest_unchurned_row, '1' = future_row_in
    );
end entity churn_engine_controlpath;

architecture structural of churn_engine_controlpath is

    component dff_r is
        port (
            clk   : in  std_logic;
            rst_n : in  std_logic;
            en    : in  std_logic;
            d     : in  std_logic;
            q     : out std_logic
        );
    end component;

    component dff_s is
        port (
            clk   : in  std_logic;
            rst_n : in  std_logic;
            en    : in  std_logic;
            d     : in  std_logic;
            q     : out std_logic
        );
    end component;

    -- One-Hot Present State Wires
    signal s1, s2                                : std_logic;
    signal s3_req, s3_wait                       : std_logic;
    signal s4_req, s4_wait, s5                   : std_logic;
    signal s6, s7_req, s7_wait, s8, s9, s10      : std_logic;

    -- One-Hot Next State Wires
    signal d_s1, d_s2                            : std_logic;
    signal d_s3_req, d_s3_wait                   : std_logic;
    signal d_s4_req, d_s4_wait, d_s5               : std_logic;
    signal d_s6, d_s7_req, d_s7_wait, d_s8, d_s9, d_s10 : std_logic;

    -- Internal Mealy Helper Wires
    signal rd_s3_done, rd_fut_done, wr_done      : std_logic;
    signal start_new_epoch                       : std_logic;
    signal ram_erase_d                           : std_logic;

begin

    ----------------------------------------------------------------------------
    -- 1. One-Hot State Register Bank (S1 resets to '1', all others to '0')
    ----------------------------------------------------------------------------
    U_S1      : dff_s port map (clk => clk, rst_n => rst_n, en => '1', d => d_s1,      q => s1);
    U_S2      : dff_r port map (clk => clk, rst_n => rst_n, en => '1', d => d_s2,      q => s2);
    U_S3_REQ  : dff_r port map (clk => clk, rst_n => rst_n, en => '1', d => d_s3_req,  q => s3_req);
    U_S3_WAIT : dff_r port map (clk => clk, rst_n => rst_n, en => '1', d => d_s3_wait, q => s3_wait);
    U_S4_REQ  : dff_r port map (clk => clk, rst_n => rst_n, en => '1', d => d_s4_req,  q => s4_req);
    U_S4_WAIT : dff_r port map (clk => clk, rst_n => rst_n, en => '1', d => d_s4_wait, q => s4_wait);
    U_S5      : dff_r port map (clk => clk, rst_n => rst_n, en => '1', d => d_s5,      q => s5);
    U_S6      : dff_r port map (clk => clk, rst_n => rst_n, en => '1', d => d_s6,      q => s6);
    U_S7_REQ  : dff_r port map (clk => clk, rst_n => rst_n, en => '1', d => d_s7_req,  q => s7_req);
    U_S7_WAIT : dff_r port map (clk => clk, rst_n => rst_n, en => '1', d => d_s7_wait, q => s7_wait);
    U_S8      : dff_r port map (clk => clk, rst_n => rst_n, en => '1', d => d_s8,      q => s8);
    U_S9      : dff_r port map (clk => clk, rst_n => rst_n, en => '1', d => d_s9,      q => s9);
    U_S10     : dff_r port map (clk => clk, rst_n => rst_n, en => '1', d => d_s10,     q => s10);

    ----------------------------------------------------------------------------
    -- 2. Next-State Combinational Logic (Aligned with Behavioral S1 Behavior)
    ----------------------------------------------------------------------------
    start_new_epoch <= both_buf_empty and lowest_is_zero;

    d_s1      <= (s1 and (all_rows_churned or (not start_churn)))
                 or (s10 and both_buf_empty);

    d_s2      <= s1 and (not all_rows_churned) and start_churn and start_new_epoch;

    d_s3_req  <= (s1 and (not all_rows_churned) and start_churn and (not start_new_epoch))
                 or s2
                 or (s3_req and (not ram_grant))
                 or (s5 and ram_grant and (not i_is_max));

    d_s3_wait <= (s3_req and ram_grant)
                 or (s3_wait and (not ram_rvalid));

    d_s4_req  <= (s3_wait and ram_rvalid)
                 or (s4_req and (not ram_grant));

    d_s4_wait <= (s4_req and ram_grant)
                 or (s4_wait and (not ram_rvalid));

    d_s5      <= (s4_wait and ram_rvalid)
                 or (s5 and (not ram_grant));

    d_s6      <= (s5 and ram_grant and i_is_max)
                 or (s9 and (not i_is_max))
                 or (s10 and (not both_buf_empty));

    d_s7_req  <= (s6 and row_buf_valid_i)
                 or (s7_req and (not ram_grant));

    d_s7_wait <= (s7_req and ram_grant)
                 or (s7_wait and (not ram_rvalid));

    d_s8      <= (s7_wait and ram_rvalid)
                 or (s8 and (not ram_grant));

    d_s9      <= (s6 and (not row_buf_valid_i))
                 or (s8 and ram_grant);

    d_s10     <= s9 and i_is_max;

    ----------------------------------------------------------------------------
    -- 3. Output Decoding Logic (Moore & Conditional Mealy Strobes)
    ----------------------------------------------------------------------------
    rd_s3_done  <= s3_wait and ram_rvalid;
    rd_fut_done <= (s4_wait or s7_wait) and ram_rvalid;
    wr_done     <= (s5 or s8) and ram_grant;

    -- Epoch & Key Control
    gen_key     <= s2;
    churn_done  <= s1 and all_rows_churned;
    key_promote <= '0';
    flag_clr    <= '0';

    -- RAM / Arbiter Interface (Moore Request & Registered Post-Read Erase)
    ram_req     <= s3_req or s4_req or s5 or s7_req or s8;
    ram_we      <= s5 or s8;
    addr_sel <= s4_req or s4_wait or s5 or s7_req or s7_wait or s8;

    ram_erase_d <= rd_s3_done or rd_fut_done;
    U_ERASE_FF  : dff_r port map (
        clk   => clk,
        rst_n => rst_n,
        en    => '1',
        d     => ram_erase_d,
        q     => ram_erase
    );

    -- Flag Table Control
    flag_we          <= rd_s3_done or rd_fut_done or wr_done;
    flag_set_erased  <= rd_s3_done or rd_fut_done;
    flag_set_churned <= wr_done;
    flag_addr_sel    <= rd_fut_done or wr_done;

    -- Block Index Counter 'i' Control
    i_clr <= s1 or s10 or (s5 and ram_grant and i_is_max);
    i_inc <= (s5 and ram_grant and (not i_is_max))
             or (s9 and (not i_is_max));

    -- 1-Block Buffer Control
    blk_buf_ld  <= rd_s3_done or s6;
    blk_src_sel <= s6;
    blk_row_sel <= s6;
    blk_vld_set <= rd_s3_done or (s6 and row_buf_valid_i);
    blk_vld_clr <= wr_done or (s6 and (not row_buf_valid_i));

    -- Full-Row Buffer Control
    row_buf_row_ld <= rd_fut_done;
    row_buf_we     <= rd_fut_done and (not ram_blk_is_erased);
    row_vld_set    <= rd_fut_done and (not ram_blk_is_erased);
    row_vld_clr    <= (rd_fut_done and ram_blk_is_erased) or s6;

end architecture structural;