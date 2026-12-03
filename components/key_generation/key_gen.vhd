-- =============================================================================
-- key_gen.vhd  --  "KeyGen" for the AMTD Beneš key (CEG4912 Group 3)
-- -----------------------------------------------------------------------------
-- Makes a new 56-bit key each time the Churn Engine asks for one.
--
--   Gen      : StartChurn. A new key is captured on the cycle Gen goes from
--              '0' to '1' (edge-detected), so holding Gen high for several
--              cycles still makes ONE key and ONE Shift -- the old key is kept.
--   Key      : the key captured at the last Gen (holds between Gens)
--   NewKey   : '1' for exactly one cycle, the cycle Key changes -> drives
--              KeyStorage.Shift on the diagram
--   EntropyIn: optional random bit mixed into the generator every cycle.
--              Not on the diagram; defaults to '0'. On the FPGA a ring-oscillator
--              TRNG bit can be wired here to make the keys truly unpredictable.
--
-- How it works: a 56-bit maximal-length LFSR (taps 56,55,35,34 -- Xilinx
-- XAPP052) steps on EVERY clock, and Gen samples it. Because the churn starts
-- at a time the attacker doesn't control to the cycle, the key depends on
-- when Gen arrives.
--   * Never all zeros (the requirement: a zero key turns scrambling off): an
--     LFSR seeded non-zero never reaches zero, and a guard reloads SEED if the
--     entropy mixing ever would.
--   * Two Gens on different cycles always give different keys (period 2^56 - 1).
--
-- HONEST LIMIT (say this in the report): an LFSR alone is pseudo-random. If an
-- attacker knew SEED and the exact cycle of every churn they could predict the
-- key. EntropyIn is the hook for a real TRNG on the board.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;

entity key_gen is
    generic (
        KEY_BITS : positive := 56;
        SEED     : std_logic_vector(55 downto 0) := x"A5_3C_F0_69_0F_C3_5A"
    );
    port (
        clk       : in  std_logic;
        Greset    : in  std_logic;
        Gen       : in  std_logic;
        EntropyIn : in  std_logic := '0';
        Key       : out std_logic_vector(KEY_BITS - 1 downto 0);
        NewKey    : out std_logic
    );
end entity key_gen;

architecture rtl of key_gen is
    signal lfsr  : std_logic_vector(55 downto 0) := SEED;
    signal key_r : std_logic_vector(55 downto 0) := (others => '0');
    signal new_r : std_logic := '0';
    signal gen_d : std_logic := '0';   -- Gen one cycle ago, for edge detection
begin
    assert KEY_BITS = 56
        report "key_gen: the LFSR taps are for a 56-bit key only" severity failure;
    assert SEED /= (55 downto 0 => '0')
        report "key_gen: SEED must not be all zeros" severity failure;

    process (clk)
        variable fb   : std_logic;
        variable next_s : std_logic_vector(55 downto 0);
    begin
        if rising_edge(clk) then
            if Greset = '1' then
                lfsr  <= SEED;
                key_r <= (others => '0');
                new_r <= '0';
                gen_d <= '0';
            else
                -- step the LFSR every cycle
                fb     := lfsr(55) xor lfsr(54) xor lfsr(34) xor lfsr(33) xor EntropyIn;
                next_s := lfsr(54 downto 0) & fb;
                if next_s = (55 downto 0 => '0') then
                    next_s := SEED;                 -- never let it lock at zero
                end if;
                lfsr <= next_s;

                -- capture a key when the churn asks for one (rising edge of Gen only)
                gen_d <= Gen;
                if Gen = '1' and gen_d = '0' then
                    key_r <= lfsr;
                    new_r <= '1';
                else
                    new_r <= '0';
                end if;
            end if;
        end if;
    end process;

    Key    <= key_r;
    NewKey <= new_r;
end architecture rtl;
