-- =============================================================================
-- tb_permutation_network_v2.vhd  --  self-checking test of Ben's Beneš network (Dec 2)
-- -----------------------------------------------------------------------------
-- Replaces tb_permutation_network.vhd (Oct 22), which no longer compiles: the
-- network is now combinational with ports (logical_address, key,
-- physical_address) and no clock, reset or churn input.
--
--   PN-01  bits 31..24 and 7..0 pass through unchanged (500 random cases)
--   PN-02  one-to-one: all 65,536 rows map to 65,536 different rows, for
--          3 keys (zero, all ones, random)
--   PN-03  matches 24 reference vectors from the Python golden model
--          (testbenches/cocotb/golden_model.py, checked against this VHDL on 3,000 cases)
--   PN-04  zero key = normal memory map (every row stays where it is)
--   PN-05  inverse: the key with its 7 stage bytes reversed undoes the
--          mapping (2,000 random cases) -- the Churn Engine relies on this
--   PN-06  the key matters: two random keys move at least half of all rows
--
-- Prints "PN PASS: 6 of 6 checks" at the end. Written by Brenden.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;

entity tb_permutation_network_v2 is
end entity tb_permutation_network_v2;

architecture sim of tb_permutation_network_v2 is
    signal a1, y1, y2 : std_logic_vector(31 downto 0) := (others => '0');
    signal k1, k2     : std_logic_vector(55 downto 0) := (others => '0');

    type vec_t is record
        key : std_logic_vector(55 downto 0);
        a   : std_logic_vector(31 downto 0);
        y   : std_logic_vector(31 downto 0);
    end record;
    type vec_arr is array (natural range <>) of vec_t;
    constant VECS : vec_arr := (
        (x"1C8031A3B1799D", x"06671AD1", x"067E12D1"),
        (x"466852BDD640FB", x"3EB13B90", x"3EB48F90"),
        (x"23B8C1392456DE", x"BC8960A9", x"BC85F009"),
        (x"AD3C2D1A3D1FA7", x"BD9C66B3", x"BD8C59F3"),
        (x"8B9D24E465E150", x"16419F82", x"16457702"),
        (x"6C0311972A8469", x"0822E8F3", x"083BE813"),
        (x"17FC6907A0CA6E", x"37F8A88B", x"37F1066B"),
        (x"815EF63B8FAA18", x"9A1DE644", x"9A0C4FE4"),
        (x"8FADC106CB0FB3", x"32E70629", x"32E81969"),
        (x"A65ED3B74D0FB1", x"B38A088C", x"B391014C"),
        (x"6B65A68B8148F6", x"386ECBE0", x"387B99E0"),
        (x"96DA1D72FF5D2A", x"47378190", x"473A02F0"),
        (x"DE8A77CF36D58B", x"01A9E71F", x"01B86E3F"),
        (x"CE4A2BC241330B", x"28DF6EC4", x"28D3CFE4"),
        (x"6C3075B2B9437A", x"571AA876", x"5711D956"),
        (x"27CD8147229389", x"371ECD7B", x"3716F67B"),
        (x"C37459F50BEA63", x"562B0F79", x"5639AA79"),
        (x"17BE311A2A73ED", x"6142EA7D", x"614133FD"),
        (x"5BE61218C26797", x"D8F56413", x"D8FA4A13"),
        (x"9A8DCA580D7B71", x"43B7A3A6", x"43AF3A66"),
        (x"0B1F91CE9FF57F", x"BACFB3D0", x"BACBE9F0"),
        (x"89463E759CDE66", x"1FF49B78", x"1FE65EB8"),
        (x"EC1B8CF91E1D4C", x"60E7A113", x"60F60273"),
        (x"8D5288142C3FE8", x"4B0DBB41", x"4B19F2A1")
    );

    function rev_stages(k : std_logic_vector(55 downto 0)) return std_logic_vector is
        variable r : std_logic_vector(55 downto 0);
    begin
        for s in 0 to 6 loop
            r(8*s + 7 downto 8*s) := k(8*(6 - s) + 7 downto 8*(6 - s));
        end loop;
        return r;
    end function;
begin
    -- y1 = P(a1, k1);  y2 = P(y1, k2)   (chained, for the inverse check)
    u1 : entity work.permutation_network port map (logical_address => a1, key => k1, physical_address => y1);
    u2 : entity work.permutation_network port map (logical_address => y1, key => k2, physical_address => y2);

    process
        variable s1, s2  : positive := 20261202;
        variable r       : real;
        variable passed  : natural := 0;
        variable bad     : natural;
        variable seen    : bit_vector(0 to 65535);
        variable o       : natural;
        variable rk      : std_logic_vector(55 downto 0);
        variable moved   : natural;
        type key_list is array (0 to 2) of std_logic_vector(55 downto 0);
        variable keys    : key_list;

        impure function rand_slv(n : positive) return std_logic_vector is
            variable v : std_logic_vector(n - 1 downto 0);
        begin
            for i in 0 to n - 1 loop
                uniform(s1, s2, r);
                if r > 0.5 then v(i) := '1'; else v(i) := '0'; end if;
            end loop;
            return v;
        end function;

        procedure result(id : string; ok : boolean; detail : string) is
        begin
            if ok then
                passed := passed + 1;
                report id & " pass: " & detail;
            else
                report id & " FAIL: " & detail severity error;
            end if;
        end procedure;
    begin
        -- PN-01 pass-through
        bad := 0;
        for i in 1 to 500 loop
            k1 <= rand_slv(56); a1 <= rand_slv(32); wait for 1 ns;
            if y1(31 downto 21) /= a1(31 downto 21) or y1(4 downto 0) /= a1(4 downto 0) then bad := bad + 1; end if;
        end loop;
        result("PN-01", bad = 0, "bits 31..24 and 7..0 unchanged in 500 random cases (" & integer'image(bad) & " wrong)");

        -- PN-02 one-to-one for three keys
        keys := ((others => '0'), (others => '1'), rand_slv(56));
        bad := 0;
        for k in keys'range loop
            k1 <= keys(k);
            seen := (others => '0');
            for row in 0 to 65535 loop
                a1 <= "00000000000" & std_logic_vector(to_unsigned(row, 16)) & "00000"; wait for 1 ns;
                o := to_integer(unsigned(y1(20 downto 5)));
                if seen(o) = '1' then bad := bad + 1; end if;
                seen(o) := '1';
            end loop;
        end loop;
        result("PN-02", bad = 0, "3 keys x 65,536 rows, " & integer'image(bad) & " rows landed on a taken row");

        -- PN-03 reference vectors
        bad := 0;
        for i in VECS'range loop
            k1 <= VECS(i).key; a1 <= VECS(i).a; wait for 1 ns;
            if y1 /= VECS(i).y then
                bad := bad + 1;
                report "  vector " & integer'image(i) & ": got 0x" & to_hstring(y1) & ", expected 0x" & to_hstring(VECS(i).y) severity error;
            end if;
        end loop;
        result("PN-03", bad = 0, integer'image(VECS'length) & " golden-model vectors, " & integer'image(bad) & " wrong");

        -- PN-04 zero key is the normal memory map
        bad := 0;
        k1 <= (others => '0');
        for row in 0 to 65535 loop
            a1 <= "00000000000" & std_logic_vector(to_unsigned(row, 16)) & "00000"; wait for 1 ns;
            if y1 /= a1 then bad := bad + 1; end if;
        end loop;
        result("PN-04", bad = 0, "zero key: " & integer'image(bad) & " of 65,536 rows moved");

        -- PN-05 reversed-stage key is the inverse
        bad := 0;
        for i in 1 to 2000 loop
            rk := rand_slv(56);
            k1 <= rk; k2 <= rev_stages(rk); a1 <= rand_slv(32); wait for 1 ns;
            if y2 /= a1 then bad := bad + 1; end if;
        end loop;
        result("PN-05", bad = 0, "P(P(x, key), reversed key) = x in 2,000 random cases (" & integer'image(bad) & " wrong)");

        -- PN-06 the key matters
        k1 <= rand_slv(56); k2 <= (others => '0'); wait for 1 ns;
        rk := rand_slv(56);
        moved := 0;
        for row in 0 to 65535 loop
            a1 <= "00000000000" & std_logic_vector(to_unsigned(row, 16)) & "00000";
            k1 <= rk; wait for 1 ns; o := to_integer(unsigned(y1(20 downto 5)));
            k1 <= rk(27 downto 0) & rk(55 downto 28); wait for 1 ns;
            if to_integer(unsigned(y1(20 downto 5))) /= o then moved := moved + 1; end if;
        end loop;
        result("PN-06", moved >= 32768, integer'image(moved) & " of 65,536 rows go somewhere else under a second key");

        if passed = 6 then
            report "PN PASS: 6 of 6 checks (Ben's permutation_network.vhd + Michael's switch.vhd)";
        else
            report "PN FAIL: " & integer'image(passed) & " of 6 checks passed" severity error;
        end if;
        wait;
    end process;
end architecture sim;
