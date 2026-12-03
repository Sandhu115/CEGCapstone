-- =============================================================================
-- request_path.vhd  --  CPU request path of the AMTD controller (structural)
-- -----------------------------------------------------------------------------
-- Address contract (Dec 2): Base [31:21] | Index [20:5] | Block [4:2] | Byte [1:0].
-- The Beneš networks permute the Index; the Flag Table keeps one Mov/Buff pair
-- per block (Index & Block, 19 bits), because the Churn Engine moves blocks one
-- at a time.
--
-- Wires up the top-left of the system diagram:
--
--   ProgramAddress --+--> Flag Table (Program Address) --Mov--+
--                    +--> Beneš "Old" (OldKey) --AddrOut--> A |
--                    +--> Beneš "New" (NewKey) --AddrOut--> B +-> Old/New Mux -> PhysAddress
--
-- The whole path is COMBINATIONAL: permutation_network.vhd has no
-- registers, so the flag table is read
-- combinationally to match (REGISTERED_READ => false) and the mux still gets
-- the Mov flag and both candidate addresses in the same cycle. PhysAddress
-- therefore settles in the same cycle as ProgramAddress -- it used to take 1
-- cycle, back when the Beneš was the registered placeholder.
--
-- PhysAddress is what goes to the Arbiter's CPU_Addr. KeyStorage and the Churn
-- Engine sit outside this block: their signals come in as ports so the test can
-- play the churn's role. With Ben's real Churn Engine, the Flag Table write port
-- (FlagAddr, SetFlags, MovIn, BuffIn, Epoch) is driven by churn_flag_bridge.vhd,
-- and the table is WRITE_FIRST (Dec 3) so a Buff written in this clock edge
-- already holds the request back in this edge.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;

entity request_path is
    port (
        clk            : in  std_logic;
        Greset         : in  std_logic;
        ProgramAddress : in  std_logic_vector(31 downto 0);
        OldKey         : in  std_logic_vector(55 downto 0);
        NewKey         : in  std_logic_vector(55 downto 0);
        -- Flag Table write port (from the Churn Engine)
        FlagAddr       : in  std_logic_vector(31 downto 0);
        SetFlags       : in  std_logic;
        MovIn          : in  std_logic;
        BuffIn         : in  std_logic;
        Epoch          : in  std_logic;
        -- outputs
        PhysAddress    : out std_logic_vector(31 downto 0);   -- -> Arbiter CPU_Addr
        Mov            : out std_logic;
        Buff           : out std_logic
    );
end entity request_path;

architecture structural of request_path is
    signal old_addr, new_addr : std_logic_vector(31 downto 0);
    signal mov_s              : std_logic;
begin
    u_flags : entity work.flag_table
        generic map (BLOCK_BITS => 19, OFFSET_BITS => 2, REGISTERED_READ => false,
                     WRITE_FIRST => true)   -- Dec 3: see churn_flag_bridge.vhd
        port map (
            clk => clk, Greset => Greset,
            ProgramAddress => ProgramAddress, Mov => mov_s, Buff => Buff,
            Addr => FlagAddr, SetFlags => SetFlags, MovIn => MovIn, BuffIn => BuffIn,
            Epoch => Epoch
        );

    u_old : entity work.benes_addr32
        port map (clk => clk, Greset => Greset, Addr => ProgramAddress,
                  Key => OldKey, AddrOut => old_addr);

    u_new : entity work.benes_addr32
        port map (clk => clk, Greset => Greset, Addr => ProgramAddress,
                  Key => NewKey, AddrOut => new_addr);

    u_mux : entity work.nbit_mux2
        generic map (N => 32)
        port map (A => old_addr, B => new_addr, Sel => mov_s, Y => PhysAddress);

    Mov <= mov_s;
end architecture structural;
