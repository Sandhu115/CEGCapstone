library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity churn_engine_datapath is
    generic (
        ROW_ADDR_W     : integer := 16;
        BLK_IDX_W      : integer := 3;
        BLOCKS_PER_ROW : integer := 8;
        DATA_W         : integer := 32
    );
    port (
        clk                  : in  std_logic;
        rst_n                : in  std_logic;

        -- External Data & Address Inputs
        lowest_unchurned_row : in  std_logic_vector(ROW_ADDR_W - 1 downto 0);
        future_row_in        : in  std_logic_vector(ROW_ADDR_W - 1 downto 0);
        ram_rdata            : in  std_logic_vector(DATA_W - 1 downto 0);

        -- Control Inputs from churn_engine_controlpath
        i_clr                : in  std_logic;
        i_inc                : in  std_logic;
        blk_buf_ld           : in  std_logic;
        blk_src_sel          : in  std_logic;
        blk_row_sel          : in  std_logic;
        blk_vld_set          : in  std_logic;
        blk_vld_clr          : in  std_logic;
        row_buf_we           : in  std_logic;
        row_vld_set          : in  std_logic;
        row_vld_clr          : in  std_logic;
        row_buf_row_ld       : in  std_logic;
        addr_sel             : in  std_logic;
        flag_addr_sel        : in  std_logic;

        -- Status Outputs to churn_engine_controlpath
        i_is_max             : out std_logic;
        row_buf_valid_i      : out std_logic;
        both_buf_empty       : out std_logic;
        lowest_is_zero       : out std_logic;

        -- External Outputs
        curr_row_query       : out std_logic_vector(ROW_ADDR_W - 1 downto 0);
        ram_row_addr         : out std_logic_vector(ROW_ADDR_W - 1 downto 0);
        ram_blk_idx          : out std_logic_vector(BLK_IDX_W - 1 downto 0);
        ram_wdata            : out std_logic_vector(DATA_W - 1 downto 0);
        flag_row_addr        : out std_logic_vector(ROW_ADDR_W - 1 downto 0);
        flag_blk_idx         : out std_logic_vector(BLK_IDX_W - 1 downto 0)
    );
end entity churn_engine_datapath;

architecture structural of churn_engine_datapath is

    component dff_r is
        port (
            clk, rst_n, en, d : in  std_logic;
            q                 : out std_logic
        );
    end component;

    component reg_en is
        generic (WIDTH : integer);
        port (
            clk, rst_n, en : in  std_logic;
            d              : in  std_logic_vector(WIDTH - 1 downto 0);
            q              : out std_logic_vector(WIDTH - 1 downto 0)
        );
    end component;

    component mux2to1 is
        generic (WIDTH : integer);
        port (
            sel    : in  std_logic;
            d0, d1 : in  std_logic_vector(WIDTH - 1 downto 0);
            y      : out std_logic_vector(WIDTH - 1 downto 0)
        );
    end component;

    component mux_n_to_1 is
        generic (
            N      : integer;
            DATA_W : integer;
            SEL_W  : integer
        );
        port (
            sel     : in  std_logic_vector(SEL_W - 1 downto 0);
            in_flat : in  std_logic_vector(N * DATA_W - 1 downto 0);
            y       : out std_logic_vector(DATA_W - 1 downto 0)
        );
    end component;

    component up_counter is
        generic (WIDTH : integer);
        port (
            clk, rst_n, clr, inc : in  std_logic;
            q                    : out std_logic_vector(WIDTH - 1 downto 0)
        );
    end component;

    constant MAX_IDX : std_logic_vector(BLK_IDX_W - 1 downto 0) :=
        std_logic_vector(to_unsigned(BLOCKS_PER_ROW - 1, BLK_IDX_W));

    -- Counter & Comparator Signals
    signal i_val            : std_logic_vector(BLK_IDX_W - 1 downto 0);
    signal imax_chain       : std_logic_vector(BLK_IDX_W downto 0);
    signal low_zero_chain   : std_logic_vector(ROW_ADDR_W downto 0);

    -- 1-Block Buffer Signals
    signal blk_data_in      : std_logic_vector(DATA_W - 1 downto 0);
    signal blk_buf_q        : std_logic_vector(DATA_W - 1 downto 0);
    signal blk_row_in       : std_logic_vector(ROW_ADDR_W - 1 downto 0);
    signal blk_row_q        : std_logic_vector(ROW_ADDR_W - 1 downto 0);
    signal blk_vld_en       : std_logic;
    signal blk_vld_d        : std_logic;
    signal blk_vld_q        : std_logic;

    -- Full-Row Buffer & Per-Block Row Tag Array Signals
    signal row_buf_flat     : std_logic_vector(BLOCKS_PER_ROW * DATA_W - 1 downto 0);
    signal row_buf_rdata_i  : std_logic_vector(DATA_W - 1 downto 0);
    signal row_tag_flat     : std_logic_vector(BLOCKS_PER_ROW * ROW_ADDR_W - 1 downto 0);
    signal row_buf_row_i    : std_logic_vector(ROW_ADDR_W - 1 downto 0);
    signal row_buf_vld_vec  : std_logic_vector(BLOCKS_PER_ROW - 1 downto 0);

    -- Slot Decoder & Reduction Chains
    signal slot_sel         : std_logic_vector(BLOCKS_PER_ROW - 1 downto 0);
    signal slot_we          : std_logic_vector(BLOCKS_PER_ROW - 1 downto 0);
    signal slot_tag_we      : std_logic_vector(BLOCKS_PER_ROW - 1 downto 0);
    signal slot_vld_en      : std_logic_vector(BLOCKS_PER_ROW - 1 downto 0);
    signal slot_vld_d       : std_logic;
    signal rvld_mux_chain   : std_logic_vector(BLOCKS_PER_ROW downto 0);
    signal empty_or_chain   : std_logic_vector(BLOCKS_PER_ROW downto 0);

begin

    ----------------------------------------------------------------------------
    -- 1. Block Index Counter 'i', (i == n - 1), and (lowest_row == 0) Comparators
    ----------------------------------------------------------------------------
    U_IDX_CNT : up_counter
        generic map (WIDTH => BLK_IDX_W)
        port map (
            clk   => clk,
            rst_n => rst_n,
            clr   => i_clr,
            inc   => i_inc,
            q     => i_val
        );

    imax_chain(0) <= '1';
    GEN_IMAX : for b in 0 to BLK_IDX_W - 1 generate
        imax_chain(b + 1) <= imax_chain(b) and (i_val(b) xnor MAX_IDX(b));
    end generate;
    i_is_max <= imax_chain(BLK_IDX_W);

    low_zero_chain(0) <= '0';
    GEN_LOW_ZERO : for b in 0 to ROW_ADDR_W - 1 generate
        low_zero_chain(b + 1) <= low_zero_chain(b) or lowest_unchurned_row(b);
    end generate;
    lowest_is_zero <= not low_zero_chain(ROW_ADDR_W);

    ram_blk_idx  <= i_val;
    flag_blk_idx <= i_val;

    ----------------------------------------------------------------------------
    -- 2. 1-Block Buffer, Row Tag Register & Valid Flip-Flop
    ----------------------------------------------------------------------------
    U_BLK_DATA_MUX : mux2to1
        generic map (WIDTH => DATA_W)
        port map (
            sel => blk_src_sel,
            d0  => ram_rdata,
            d1  => row_buf_rdata_i,
            y   => blk_data_in
        );

    U_BLK_BUF : reg_en
        generic map (WIDTH => DATA_W)
        port map (
            clk   => clk,
            rst_n => rst_n,
            en    => blk_buf_ld,
            d     => blk_data_in,
            q     => blk_buf_q
        );

    U_BLK_ROW_MUX : mux2to1
        generic map (WIDTH => ROW_ADDR_W)
        port map (
            sel => blk_row_sel,
            d0  => lowest_unchurned_row,
            d1  => row_buf_row_i,
            y   => blk_row_in
        );

    U_BLK_ROW_REG : reg_en
        generic map (WIDTH => ROW_ADDR_W)
        port map (
            clk   => clk,
            rst_n => rst_n,
            en    => blk_buf_ld,
            d     => blk_row_in,
            q     => blk_row_q
        );

    blk_vld_en <= blk_vld_set or blk_vld_clr;
    blk_vld_d  <= blk_vld_set and (not blk_vld_clr);
    U_BLK_VLD : dff_r port map (
        clk   => clk,
        rst_n => rst_n,
        en    => blk_vld_en,
        d     => blk_vld_d,
        q     => blk_vld_q
    );

    ram_wdata      <= blk_buf_q;
    curr_row_query <= blk_row_q;

    ----------------------------------------------------------------------------
    -- 3. Full-Row Buffer (n Blocks + Per-Block Row Tags + Valid Vector)
    ----------------------------------------------------------------------------
    slot_vld_d <= row_vld_set and (not row_vld_clr);

    GEN_ROW_BUF : for k in 0 to BLOCKS_PER_ROW - 1 generate
        constant K_VEC  : std_logic_vector(BLK_IDX_W - 1 downto 0) :=
            std_logic_vector(to_unsigned(k, BLK_IDX_W));
        signal eq_chain : std_logic_vector(BLK_IDX_W downto 0);
    begin
        eq_chain(0) <= '1';
        GEN_EQ : for b in 0 to BLK_IDX_W - 1 generate
            eq_chain(b + 1) <= eq_chain(b) and (i_val(b) xnor K_VEC(b));
        end generate;
        slot_sel(k) <= eq_chain(BLK_IDX_W);

        slot_we(k)     <= row_buf_we and slot_sel(k);
        slot_tag_we(k) <= row_buf_row_ld and slot_sel(k);
        slot_vld_en(k) <= (row_vld_set or row_vld_clr) and slot_sel(k);

        U_SLOT_DATA : reg_en
            generic map (WIDTH => DATA_W)
            port map (
                clk   => clk,
                rst_n => rst_n,
                en    => slot_we(k),
                d     => ram_rdata,
                q     => row_buf_flat((k + 1) * DATA_W - 1 downto k * DATA_W)
            );

        U_SLOT_TAG : reg_en
            generic map (WIDTH => ROW_ADDR_W)
            port map (
                clk   => clk,
                rst_n => rst_n,
                en    => slot_tag_we(k),
                d     => future_row_in,
                q     => row_tag_flat((k + 1) * ROW_ADDR_W - 1 downto k * ROW_ADDR_W)
            );

        U_SLOT_VLD : dff_r
            port map (
                clk   => clk,
                rst_n => rst_n,
                en    => slot_vld_en(k),
                d     => slot_vld_d,
                q     => row_buf_vld_vec(k)
            );
    end generate;

    U_ROW_READ_MUX : mux_n_to_1
        generic map (
            N      => BLOCKS_PER_ROW,
            DATA_W => DATA_W,
            SEL_W  => BLK_IDX_W
        )
        port map (
            sel     => i_val,
            in_flat => row_buf_flat,
            y       => row_buf_rdata_i
        );

    U_ROW_TAG_MUX : mux_n_to_1
        generic map (
            N      => BLOCKS_PER_ROW,
            DATA_W => ROW_ADDR_W,
            SEL_W  => BLK_IDX_W
        )
        port map (
            sel     => i_val,
            in_flat => row_tag_flat,
            y       => row_buf_row_i
        );

    rvld_mux_chain(0) <= '0';
    empty_or_chain(0) <= blk_vld_q;
    GEN_STATUS : for k in 0 to BLOCKS_PER_ROW - 1 generate
        rvld_mux_chain(k + 1) <= rvld_mux_chain(k) or (row_buf_vld_vec(k) and slot_sel(k));
        empty_or_chain(k + 1) <= empty_or_chain(k) or row_buf_vld_vec(k);
    end generate;

    row_buf_valid_i <= rvld_mux_chain(BLOCKS_PER_ROW);
    both_buf_empty  <= not empty_or_chain(BLOCKS_PER_ROW);

    ----------------------------------------------------------------------------
    -- 4. Downstream RAM & Flag Table Row Address Multiplexers
    ----------------------------------------------------------------------------
    U_RAM_ADDR_MUX : mux2to1
        generic map (WIDTH => ROW_ADDR_W)
        port map (
            sel => addr_sel,
            d0  => lowest_unchurned_row,
            d1  => future_row_in,
            y   => ram_row_addr
        );

    U_FLAG_ADDR_MUX : mux2to1
        generic map (WIDTH => ROW_ADDR_W)
        port map (
            sel => flag_addr_sel,
            d0  => lowest_unchurned_row,
            d1  => future_row_in,
            y   => flag_row_addr
        );

end architecture structural;