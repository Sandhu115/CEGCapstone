-- =============================================================================
-- nbit_mux2.vhd  --  N-bit 2-to-1 multiplexer (CEG4912 Group 3, AMTD)
-- -----------------------------------------------------------------------------
-- Used as the "Old/New Mux" on the system diagram: A = address from the "Old"
-- Beneš network, B = address from the "New" one, Sel = the block's Mov flag
-- from the Flag Table.  Sel = '0' -> Y = A (old key), Sel = '1' -> Y = B (new key).
-- Combinational (no clock): adds no cycles to a request.
-- Generic N sets the width (32 on the diagram; any N >= 1 works).
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;

entity nbit_mux2 is
    generic (
        N : positive := 32
    );
    port (
        A   : in  std_logic_vector(N - 1 downto 0);
        B   : in  std_logic_vector(N - 1 downto 0);
        Sel : in  std_logic;
        Y   : out std_logic_vector(N - 1 downto 0)
    );
end entity nbit_mux2;

architecture dataflow of nbit_mux2 is
begin
    Y <= B when Sel = '1' else A;
end architecture dataflow;
