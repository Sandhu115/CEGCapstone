library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity churn_engine is
    generic (
        ROW_ADDR_W     : integer := 16;  -- Matches 16-bit Benes window [23:8]
        BLK_IDX_W      : integer := 3;   -- 8 blocks per row
        BLOCKS_PER_ROW : integer := 8;
        DATA_W         : integer := 32
    );
    port (
        clk                  : in  std_logic;
        rst_n                : in  std_logic;
        start_churn          : in  std_logic; 
        
        -- KeyGen / TRNG Interface
        gen_new_key          : out std_logic; 

        -- External Translation Lookups (Abstracted from Top-Level)
        curr_row_query       : out std_logic_vector(ROW_ADDR_W - 1 downto 0);
        future_row_in        : in  std_logic_vector(ROW_ADDR_W - 1 downto 0);

        -- Flag Table Interface
        lowest_unchurned_row : in  std_logic_vector(ROW_ADDR_W - 1 downto 0);
        all_rows_churned     : in  std_logic; 
        flag_we              : out std_logic;
        flag_addr            : out std_logic_vector(31 downto 0);
        flag_mov             : out std_logic; 
        flag_buff            : out std_logic; 
        ram_blk_is_erased    : in  std_logic; 

        -- RAM / Arbiter Interface
        ram_req              : out std_logic;
        ram_grant            : in  std_logic; 
        ram_rvalid           : in  std_logic; 
        ram_erase            : out std_logic; 
        ram_address          : out std_logic_vector(31 downto 0);
        ram_data_in          : in  std_logic_vector(DATA_W - 1 downto 0); 
        ram_data_out         : out std_logic_vector(DATA_W - 1 downto 0); 
        ram_we               : out std_logic; 
        ram_oe               : out std_logic; 

        churn_done           : out std_logic
    );
end entity churn_engine;

architecture behavioral of churn_engine is

    type state_t is (
        S1_CHECK_START,
        S2_GEN_KEY,
        S3_REQ_UNCHURNED,
        S3_WAIT_READ,
        S4_REQ_FUTURE,
        S4_WAIT_READ,
        S5_WRITE_FUTURE,
        S6_LOAD_BLK_BUF,
        S7_REQ_FUTURE,
        S7_WAIT_READ,
        S8_WRITE_FUTURE,
        S9_INC_CHECK,
        S10_CYCLE_CHECK
    );
    signal state : state_t := S1_CHECK_START;

    signal block_buffer    : std_logic_vector(DATA_W - 1 downto 0) := (others => '0');
    signal block_buf_valid : std_logic := '0';
    signal block_buf_row   : std_logic_vector(ROW_ADDR_W - 1 downto 0) := (others => '0');

    type row_buf_t is array (0 to BLOCKS_PER_ROW - 1) of std_logic_vector(DATA_W - 1 downto 0);
    type row_addr_arr_t is array (0 to BLOCKS_PER_ROW - 1) of std_logic_vector(ROW_ADDR_W - 1 downto 0);
    
    signal row_buffer      : row_buf_t := (others => (others => '0'));
    signal row_buf_valid   : std_logic_vector(BLOCKS_PER_ROW - 1 downto 0) := (others => '0');
    signal row_buf_row     : row_addr_arr_t := (others => (others => '0'));

    signal i               : integer range 0 to BLOCKS_PER_ROW := 0;
    constant ZERO_ROW      : std_logic_vector(ROW_ADDR_W - 1 downto 0) := (others => '0');

    -- Generic address packer: places row in [8 + ROW_ADDR_W - 1 : 8] (Benes window)
    -- and block index in [BLK_IDX_W - 1 : 0]
    function make_32b_addr(r : std_logic_vector(ROW_ADDR_W - 1 downto 0); b : integer) return std_logic_vector is
        variable addr : std_logic_vector(31 downto 0) := (others => '0');
    begin
        addr(8 + ROW_ADDR_W - 1 downto 8) := r;
        addr(BLK_IDX_W - 1 downto 0)      := std_logic_vector(to_unsigned(b, BLK_IDX_W));
        return addr;
    end function;

begin

    curr_row_query <= block_buf_row;
    ram_oe         <= ram_req and (not ram_we);

    process(clk, rst_n)
        variable both_buffers_empty : boolean;
    begin
        if rst_n = '0' then
            state            <= S1_CHECK_START;
            i                <= 0;
            block_buffer     <= (others => '0');
            block_buf_valid  <= '0';
            block_buf_row    <= (others => '0');
            row_buffer       <= (others => (others => '0'));
            row_buf_valid    <= (others => '0');
            row_buf_row      <= (others => (others => '0'));
            gen_new_key      <= '0';
            flag_we          <= '0';
            flag_addr        <= (others => '0');
            flag_mov         <= '0';
            flag_buff        <= '0';
            ram_req          <= '0';
            ram_we           <= '0';
            ram_erase        <= '0';
            ram_address      <= (others => '0');
            ram_data_out     <= (others => '0');
            churn_done       <= '0';

        elsif rising_edge(clk) then
            gen_new_key      <= '0';
            flag_we          <= '0';
            flag_mov         <= '0';
            flag_buff        <= '0';
            ram_erase        <= '0';
            churn_done       <= '0';

            both_buffers_empty := (block_buf_valid = '0') and
                                  (row_buf_valid = (row_buf_valid'range => '0'));

            case state is

                when S1_CHECK_START =>
                    i <= 0;
                    if all_rows_churned = '1' then
                        churn_done <= '1';
                    elsif start_churn = '1' then
                        if both_buffers_empty and (lowest_unchurned_row = ZERO_ROW) then
                            state <= S2_GEN_KEY;
                        else
                            state <= S3_REQ_UNCHURNED;
                        end if;
                    end if;

                when S2_GEN_KEY =>
                    gen_new_key <= '1';
                    state       <= S3_REQ_UNCHURNED;

                when S3_REQ_UNCHURNED =>
                    ram_req     <= '1';
                    ram_we      <= '0'; 
                    ram_address <= make_32b_addr(lowest_unchurned_row, i);

                    if ram_grant = '1' then
                        ram_req <= '0';
                        state   <= S3_WAIT_READ;
                    end if;

                when S3_WAIT_READ =>
                    if ram_rvalid = '1' then
                        block_buffer    <= ram_data_in;
                        block_buf_valid <= '1';
                        block_buf_row   <= lowest_unchurned_row;

                        ram_erase       <= '1';
                        flag_we         <= '1';
                        flag_addr       <= make_32b_addr(lowest_unchurned_row, i);
                        flag_buff       <= '1';

                        state           <= S4_REQ_FUTURE;
                    end if;

                when S4_REQ_FUTURE =>
                    ram_req     <= '1';
                    ram_we      <= '0'; 
                    ram_address <= make_32b_addr(future_row_in, i);

                    if ram_grant = '1' then
                        ram_req <= '0';
                        state   <= S4_WAIT_READ;
                    end if;

                when S4_WAIT_READ =>
                    if ram_rvalid = '1' then
                        row_buf_row(i) <= future_row_in; 

                        if ram_blk_is_erased = '0' then
                            row_buffer(i)    <= ram_data_in;
                            row_buf_valid(i) <= '1';
                        else
                            row_buf_valid(i) <= '0';
                        end if;

                        ram_erase       <= '1';
                        flag_we         <= '1';
                        flag_addr       <= make_32b_addr(future_row_in, i);
                        flag_buff       <= '1';

                        state           <= S5_WRITE_FUTURE;
                    end if;

                when S5_WRITE_FUTURE =>
                    ram_req      <= '1';
                    ram_we       <= '1'; 
                    ram_address  <= make_32b_addr(future_row_in, i);
                    ram_data_out <= block_buffer;

                    if ram_grant = '1' then
                        ram_req         <= '0';
                        ram_we          <= '0';
                        block_buf_valid <= '0'; 

                        flag_we         <= '1';
                        flag_addr       <= make_32b_addr(future_row_in, i);
                        flag_mov        <= '1';

                        if (i + 1) /= BLOCKS_PER_ROW then
                            i     <= i + 1;
                            state <= S3_REQ_UNCHURNED;
                        else
                            i     <= 0; 
                            state <= S6_LOAD_BLK_BUF;
                        end if;
                    end if;

                when S6_LOAD_BLK_BUF =>
                    block_buffer     <= row_buffer(i);
                    block_buf_valid  <= row_buf_valid(i);
                    block_buf_row    <= row_buf_row(i); 
                    row_buf_valid(i) <= '0'; 

                    if row_buf_valid(i) = '1' then
                        state <= S7_REQ_FUTURE;
                    else
                        state <= S9_INC_CHECK;
                    end if;

                when S7_REQ_FUTURE =>
                    ram_req     <= '1';
                    ram_we      <= '0'; 
                    ram_address <= make_32b_addr(future_row_in, i);

                    if ram_grant = '1' then
                        ram_req <= '0';
                        state   <= S7_WAIT_READ;
                    end if;

                when S7_WAIT_READ =>
                    if ram_rvalid = '1' then
                        row_buf_row(i) <= future_row_in;

                        if ram_blk_is_erased = '0' then
                            row_buffer(i)    <= ram_data_in;
                            row_buf_valid(i) <= '1';
                        else
                            row_buf_valid(i) <= '0';
                        end if;

                        ram_erase       <= '1';
                        flag_we         <= '1';
                        flag_addr       <= make_32b_addr(future_row_in, i);
                        flag_buff       <= '1';

                        state           <= S8_WRITE_FUTURE;
                    end if;

                when S8_WRITE_FUTURE =>
                    ram_req      <= '1';
                    ram_we       <= '1'; 
                    ram_address  <= make_32b_addr(future_row_in, i);
                    ram_data_out <= block_buffer;

                    if ram_grant = '1' then
                        ram_req         <= '0';
                        ram_we          <= '0';
                        block_buf_valid <= '0'; 

                        flag_we         <= '1';
                        flag_addr       <= make_32b_addr(future_row_in, i);
                        flag_mov        <= '1';

                        state           <= S9_INC_CHECK;
                    end if;

                when S9_INC_CHECK =>
                    if i = (BLOCKS_PER_ROW - 1) then
                        state <= S10_CYCLE_CHECK;
                    else
                        i     <= i + 1;
                        state <= S6_LOAD_BLK_BUF;
                    end if;

                when S10_CYCLE_CHECK =>
                    i <= 0;
                    if both_buffers_empty then
                        state <= S1_CHECK_START;
                    else
                        state <= S6_LOAD_BLK_BUF;
                    end if;

            end case;
        end if;
    end process;

end architecture behavioral;