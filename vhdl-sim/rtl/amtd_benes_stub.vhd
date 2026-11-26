-- =============================================================================
-- amtd_benes_stub.vhd  --  PLACEHOLDER block-index permutation, VHDL version
-- -----------------------------------------------------------------------------
-- Same behaviour, ports and generics as rtl/amtd_benes_stub.v, written in VHDL
-- because Ben and Satveer's real design is VHDL. It proves the cocotb tests run
-- unchanged on a VHDL design under GHDL, so their file can be dropped in.
--
-- Design : Benes network, BITS version, on the BLOCK_BITS-bit block index
--          (16 -> 7 stages x 8 switches = 56 key bits K0..K6, K0 = MS byte).
--          Control bit 1 = cross (swap the two bits), 0 = straight.
--          Stage distances 1,2,4,8,4,2,1. Output registered (1 clock cycle).
-- INJECT_BUG: 1 = stage 3 stuck straight, 2 = output bit 0 stuck at 0.
-- Plain VHDL-93 so GHDL, NVC and Vivado all accept it.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;

package amtd_benes_pkg is
    function clog2(n : positive) return natural;
    function benes_key_bits(n : positive) return natural;
end package amtd_benes_pkg;

package body amtd_benes_pkg is
    function clog2(n : positive) return natural is
        variable r : natural := 0;
        variable v : natural := 1;
    begin
        while v < n loop
            v := v * 2;
            r := r + 1;
        end loop;
        return r;
    end function;

    function benes_key_bits(n : positive) return natural is
    begin
        return (2 * clog2(n) - 1) * (n / 2);
    end function;
end package body amtd_benes_pkg;

library ieee;
use ieee.std_logic_1164.all;
use work.amtd_benes_pkg.all;

entity amtd_benes_stub is
    generic (
        BLOCK_BITS : positive := 16;   -- power of two
        INJECT_BUG : natural  := 0
    );
    port (
        clk       : in  std_logic;
        rst_n     : in  std_logic;
        in_valid  : in  std_logic;
        addr_in   : in  std_logic_vector(BLOCK_BITS - 1 downto 0);               -- logical block index
        key       : in  std_logic_vector(benes_key_bits(BLOCK_BITS) - 1 downto 0); -- {K0, ..., K6}
        out_valid : out std_logic;
        addr_out  : out std_logic_vector(BLOCK_BITS - 1 downto 0)                -- physical block index
    );
end entity amtd_benes_stub;

architecture rtl of amtd_benes_stub is
    constant LG     : natural := clog2(BLOCK_BITS);
    constant STAGES : natural := 2 * LG - 1;
    constant W      : natural := BLOCK_BITS / 2;   -- switches per stage

    function benes(x : std_logic_vector(BLOCK_BITS - 1 downto 0);
                   k : std_logic_vector) return std_logic_vector is
        variable v    : std_logic_vector(BLOCK_BITS - 1 downto 0) := x;
        variable lgd  : natural;
        variable d    : natural;
        variable r    : natural;
        variable base : natural;
        variable t    : std_logic;
    begin
        for s in 0 to STAGES - 1 loop
            if s < LG then lgd := s; else lgd := 2 * LG - 2 - s; end if;
            d    := 2 ** lgd;
            base := (STAGES - 1 - s) * W;                 -- K_s = k(base + W - 1 downto base)
            for i in 0 to BLOCK_BITS - 1 loop
                if (i / d) mod 2 = 1 then                 -- i is the upper line of a switch
                    r := (i / (2 * d)) * d + (i mod d);   -- which control bit drives it
                    if k(base + r) = '1' and not (INJECT_BUG = 1 and s = 3) then
                        t        := v(i);
                        v(i)     := v(i - d);
                        v(i - d) := t;
                    end if;
                end if;
            end loop;
        end loop;
        return v;
    end function;

    signal mapped : std_logic_vector(BLOCK_BITS - 1 downto 0);
begin
    mapped <= benes(addr_in, key);

    process (clk, rst_n)
    begin
        if rst_n = '0' then
            addr_out  <= (others => '0');
            out_valid <= '0';
        elsif rising_edge(clk) then
            out_valid <= in_valid;
            if INJECT_BUG = 2 then
                addr_out <= mapped(BLOCK_BITS - 1 downto 1) & '0';
            else
                addr_out <= mapped;
            end if;
        end if;
    end process;
end architecture rtl;
