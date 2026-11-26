-- =============================================================================
-- benes_addr32.vhd  --  32-bit address wrapper around a 16-bit Beneš network
-- -----------------------------------------------------------------------------
-- The system diagram's Beneš boxes take a 32-bit "Addr." and give a 32-bit
-- "Addr. out". Only the block index Addr(21 downto 6) is permuted (64-byte
-- blocks, 16-bit index, 56-bit key); Base Addr(31 downto 22) and Offset
-- Addr(5 downto 0) pass through.
--
-- Inside is the testbench PLACEHOLDER network (amtd_benes_stub.vhd, 1-cycle
-- registered output). Base/offset are registered too so everything leaves on
-- the same cycle. When Ben and Satveer's Beneš VHDL is ready, swap it in
-- here (or replace this file with theirs if it already takes 32 bits) -- the
-- request-path test stays the same.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;

entity benes_addr32 is
    port (
        clk     : in  std_logic;
        Greset  : in  std_logic;
        Addr    : in  std_logic_vector(31 downto 0);
        Key     : in  std_logic_vector(55 downto 0);
        AddrOut : out std_logic_vector(31 downto 0)
    );
end entity benes_addr32;

architecture structural of benes_addr32 is
    signal rst_n     : std_logic;
    signal block_out : std_logic_vector(15 downto 0);
    signal pass_reg  : std_logic_vector(31 downto 0) := (others => '0');
    signal unused_v  : std_logic;
begin
    rst_n <= not Greset;

    u_benes : entity work.amtd_benes_stub
        generic map (BLOCK_BITS => 16, INJECT_BUG => 0)
        port map (
            clk       => clk,
            rst_n     => rst_n,
            in_valid  => '1',
            addr_in   => Addr(21 downto 6),
            key       => Key,
            out_valid => unused_v,
            addr_out  => block_out
        );

    process (clk)
    begin
        if rising_edge(clk) then
            if Greset = '1' then
                pass_reg <= (others => '0');
            else
                pass_reg <= Addr;
            end if;
        end if;
    end process;

    AddrOut <= pass_reg(31 downto 22) & block_out & pass_reg(5 downto 0);
end architecture structural;
