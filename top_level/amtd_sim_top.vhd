-- =============================================================================
-- amtd_sim_top.vhd  --  AMTD front end for the attack simulation (CEG4912 Group 3)
-- -----------------------------------------------------------------------------
-- Wires the parts of the Nov 25 system diagram that exist today:
--
--   StartChurn -> KeyGen -> KeyStorage (Old | New) -+-> Beneš "Old" -+
--                                                   +-> Beneš "New" -+-> Old/New Mux -> PhysAddress
--   ProgramAddress -----------> Flag Table (Mov) ------------------------^
--
-- The attack simulation (testbenches/cocotb/test_attack.py) sends the attacker's addresses in
-- through ProgramAddress and takes the physical address the hardware produces
-- out of PhysAddress. The Churn Engine and Arbiter don't exist yet, so the
-- test plays the Churn Engine: it pulses StartChurn and writes the Flag Table.
--
-- TB_OldKey / TB_NewKey are TESTBENCH OBSERVATION PORTS ONLY. They let the
-- test check the hardware against the golden model. They are not part of the
-- real controller, where the keys are never readable by software.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;

entity amtd_sim_top is
    port (
        clk            : in  std_logic;
        Greset         : in  std_logic;
        StartChurn     : in  std_logic;
        ProgramAddress : in  std_logic_vector(31 downto 0);
        -- Flag Table write port (driven by the Churn Engine; here, the test)
        FlagAddr       : in  std_logic_vector(31 downto 0);
        SetFlags       : in  std_logic;
        MovIn          : in  std_logic;
        BuffIn         : in  std_logic;
        Epoch          : in  std_logic;
        -- outputs
        PhysAddress    : out std_logic_vector(31 downto 0);
        Mov            : out std_logic;
        Buff           : out std_logic;
        TB_OldKey      : out std_logic_vector(55 downto 0);   -- testbench only
        TB_NewKey      : out std_logic_vector(55 downto 0)    -- testbench only
    );
end entity amtd_sim_top;

architecture structural of amtd_sim_top is
    signal gen_key        : std_logic_vector(55 downto 0);
    signal gen_new        : std_logic;
    signal old_k, new_k   : std_logic_vector(55 downto 0);
begin
    u_keygen : entity work.key_gen
        generic map (KEY_BITS => 56)
        port map (clk => clk, Greset => Greset, Gen => StartChurn, EntropyIn => '0',
                  Key => gen_key, NewKey => gen_new);

    u_keys : entity work.key_storage
        generic map (KEY_BITS => 56)
        port map (clk => clk, Greset => Greset, Shift => gen_new, KeyIn => gen_key,
                  OldKey => old_k, NewKey => new_k);

    u_path : entity work.request_path
        port map (clk => clk, Greset => Greset, ProgramAddress => ProgramAddress,
                  OldKey => old_k, NewKey => new_k,
                  FlagAddr => FlagAddr, SetFlags => SetFlags, MovIn => MovIn,
                  BuffIn => BuffIn, Epoch => Epoch,
                  PhysAddress => PhysAddress, Mov => Mov, Buff => Buff);

    TB_OldKey <= old_k;
    TB_NewKey <= new_k;
end architecture structural;
