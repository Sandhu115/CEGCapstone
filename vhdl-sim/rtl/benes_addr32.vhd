-- =============================================================================
-- benes_addr32.vhd  --  32-bit address wrapper around the Beneš network
-- -----------------------------------------------------------------------------
-- The system diagram's Beneš boxes take a 32-bit "Addr." and give a 32-bit
-- "Addr. out". Only the block index Addr(21 downto 6) is permuted (64-byte
-- blocks, 16-bit index, 56-bit key); Base Addr(31 downto 22) and Offset
-- Addr(5 downto 0) pass through.
--
-- Inside is permutation_network.vhd (repo root), not the testbench
-- placeholder. It already takes a 32-bit address, windows 21:6 itself and
-- passes Base and Offset through, so this file is now a thin name/port
-- adapter and nothing more.
--
-- TIMING CHANGE: the old placeholder registered its output (1 cycle) and this
-- wrapper registered Base/Offset to match. The real network is COMBINATIONAL,
-- so both of those registers are gone and AddrOut settles in the same cycle as
-- Addr. Anything downstream that assumed 1 cycle has to follow -- in
-- particular flag_table's REGISTERED_READ must be false, so the Mov flag and
-- the two candidate addresses still reach the mux together.
--
-- clk and Greset are kept in the port list so request_path.vhd does not change,
-- but the real network has no state, so they are unused here.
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
begin
    u_benes : entity work.permutation_network
        port map (
            logical_address  => Addr,
            key              => Key,
            physical_address => AddrOut
        );
end architecture structural;
