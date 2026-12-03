--------------------------------------------------------------------------------
-- 1. dff_r: 1-bit D-Flip-Flop with Enable & Active-Low Async Reset to '0'
--------------------------------------------------------------------------------
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity dff_r is
    port (
        clk   : in  std_logic;
        rst_n : in  std_logic;
        en    : in  std_logic;
        d     : in  std_logic;
        q     : out std_logic
    );
end entity dff_r;

architecture rtl of dff_r is
begin
    process(clk, rst_n)
    begin
        if rst_n = '0' then
            q <= '0';
        elsif rising_edge(clk) then
            if en = '1' then
                q <= d;
            end if;
        end if;
    end process;
end architecture rtl;

--------------------------------------------------------------------------------
-- 2. dff_s: 1-bit D-Flip-Flop with Enable & Active-Low Async Preset to '1'
--------------------------------------------------------------------------------
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity dff_s is
    port (
        clk   : in  std_logic;
        rst_n : in  std_logic;
        en    : in  std_logic;
        d     : in  std_logic;
        q     : out std_logic
    );
end entity dff_s;

architecture rtl of dff_s is
begin
    process(clk, rst_n)
    begin
        if rst_n = '0' then
            q <= '1';
        elsif rising_edge(clk) then
            if en = '1' then
                q <= d;
            end if;
        end if;
    end process;
end architecture rtl;

--------------------------------------------------------------------------------
-- 3. reg_en: Parameterized Register Built Structurally from dff_r
--------------------------------------------------------------------------------
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity reg_en is
    generic (
        WIDTH : integer := 8
    );
    port (
        clk   : in  std_logic;
        rst_n : in  std_logic;
        en    : in  std_logic;
        d     : in  std_logic_vector(WIDTH - 1 downto 0);
        q     : out std_logic_vector(WIDTH - 1 downto 0)
    );
end entity reg_en;

architecture structural of reg_en is
    component dff_r is
        port (
            clk   : in  std_logic;
            rst_n : in  std_logic;
            en    : in  std_logic;
            d     : in  std_logic;
            q     : out std_logic
        );
    end component;
begin
    GEN_REG : for b in 0 to WIDTH - 1 generate
        U_FF : dff_r
            port map (
                clk   => clk,
                rst_n => rst_n,
                en    => en,
                d     => d(b),
                q     => q(b)
            );
    end generate;
end architecture structural;

--------------------------------------------------------------------------------
-- 4. mux2to1: Parameterized 2-to-1 Multiplexer
--------------------------------------------------------------------------------
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity mux2to1 is
    generic (
        WIDTH : integer := 8
    );
    port (
        sel : in  std_logic;
        d0  : in  std_logic_vector(WIDTH - 1 downto 0);
        d1  : in  std_logic_vector(WIDTH - 1 downto 0);
        y   : out std_logic_vector(WIDTH - 1 downto 0)
    );
end entity mux2to1;

architecture structural of mux2to1 is
begin
    y <= d1 when sel = '1' else d0;
end architecture structural;

--------------------------------------------------------------------------------
-- 5. mux_n_to_1: Parameterized N-to-1 Multiplexer (Flat Input Bus)
--------------------------------------------------------------------------------
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity mux_n_to_1 is
    generic (
        N      : integer := 8;
        DATA_W : integer := 32;
        SEL_W  : integer := 3
    );
    port (
        sel     : in  std_logic_vector(SEL_W - 1 downto 0);
        in_flat : in  std_logic_vector(N * DATA_W - 1 downto 0);
        y       : out std_logic_vector(DATA_W - 1 downto 0)
    );
end entity mux_n_to_1;

architecture structural of mux_n_to_1 is
    type stage_t is array (0 to N) of std_logic_vector(DATA_W - 1 downto 0);
    signal or_chain : stage_t;
begin
    or_chain(0) <= (others => '0');

    GEN_MUX : for k in 0 to N - 1 generate
        constant K_VEC    : std_logic_vector(SEL_W - 1 downto 0) :=
            std_logic_vector(to_unsigned(k, SEL_W));
        signal eq_chain   : std_logic_vector(SEL_W downto 0);
        signal masked_val : std_logic_vector(DATA_W - 1 downto 0);
    begin
        eq_chain(0) <= '1';
        GEN_EQ : for b in 0 to SEL_W - 1 generate
            eq_chain(b + 1) <= eq_chain(b) and (sel(b) xnor K_VEC(b));
        end generate;

        masked_val <= in_flat((k + 1) * DATA_W - 1 downto k * DATA_W)
                      when eq_chain(SEL_W) = '1'
                      else (others => '0');

        or_chain(k + 1) <= or_chain(k) or masked_val;
    end generate;

    y <= or_chain(N);
end architecture structural;

--------------------------------------------------------------------------------
-- 6. up_counter: Structural Synchronous Up-Counter (clr overrides inc)
--------------------------------------------------------------------------------
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

entity up_counter is
    generic (
        WIDTH : integer := 3
    );
    port (
        clk   : in  std_logic;
        rst_n : in  std_logic;
        clr   : in  std_logic;
        inc   : in  std_logic;
        q     : out std_logic_vector(WIDTH - 1 downto 0)
    );
end entity up_counter;

architecture structural of up_counter is
    component dff_r is
        port (
            clk   : in  std_logic;
            rst_n : in  std_logic;
            en    : in  std_logic;
            d     : in  std_logic;
            q     : out std_logic
        );
    end component;

    signal q_i     : std_logic_vector(WIDTH - 1 downto 0);
    signal sum_bit : std_logic_vector(WIDTH - 1 downto 0);
    signal d_in    : std_logic_vector(WIDTH - 1 downto 0);
    signal carry   : std_logic_vector(WIDTH downto 0);
    signal ff_en   : std_logic;
begin
    carry(0) <= '1';
    ff_en    <= clr or inc;

    GEN_CNT : for b in 0 to WIDTH - 1 generate
        sum_bit(b)   <= q_i(b) xor carry(b);
        carry(b + 1) <= q_i(b) and carry(b);
        d_in(b)      <= sum_bit(b) and (not clr);

        U_FF : dff_r
            port map (
                clk   => clk,
                rst_n => rst_n,
                en    => ff_en,
                d     => d_in(b),
                q     => q_i(b)
            );
    end generate;

    q <= q_i;
end architecture structural;