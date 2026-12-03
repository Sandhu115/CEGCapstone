-- =============================================================================
-- amtd_mem_top.vhd  --  AMTD front end with memory behind it
-- -----------------------------------------------------------------------------
-- amtd_sim_top produces a physical address and stops there. This adds the RAM,
-- so a program can actually store and retrieve data and the churn can be shown
-- to preserve it:
--
--   ProgramAddress --> request_path --> PhysAddress --+
--                      (KeyGen, KeyStorage,           |
--                       Flag Table, Benes x2, Mux)    +--> port mux --> RAM
--   ChurnAddr ---------------------------------------+        ^
--     (already physical: the churn works below translation)    |
--                                                    the Arbiter replaces this
--
-- Two masters, one single-port RAM:
--
--   CPU side   gives a LOGICAL address, which is translated by request_path.
--              PhysAddress(20 downto 2) is the word address.
--   Churn side gives a PHYSICAL address directly and bypasses translation,
--              because relocating a block is work done below the mapping.
--
-- The port mux here is deliberately minimal: CPU wins, churn uses idle cycles,
-- and there is no starvation protection. arbiter_toplevel.vhd does this
-- properly, with a watchdog; swapping it in is the next integration step and
-- the reason the two sides are kept as separate request/grant-shaped ports.
--
-- Address layout (32-byte blocks):
--   31:21 base | 20:5 block index (permuted) | 4:2 word | 1:0 byte
--   RAM word address = addr(20 downto 2) = 19 bits, one 32-bit word each.
--   Bits 1:0 never reach the RAM: selecting a byte inside a word happens
--   above this level, and nothing does it yet.
--
-- TB_OldKey / TB_NewKey are TESTBENCH OBSERVATION PORTS ONLY, so a test can
-- check the hardware against the golden model. They are not part of the real
-- controller, where the keys are never readable.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;

entity amtd_mem_top is
    generic (
        MEM_BITS : positive := 19          -- words actually stored; 19 -> 2 MB
    );
    port (
        clk            : in  std_logic;
        Greset         : in  std_logic;
        StartChurn     : in  std_logic;

        -- CPU side: LOGICAL address, translated by the request path
        ProgramAddress : in  std_logic_vector(31 downto 0);
        CpuWData       : in  std_logic_vector(31 downto 0);
        CpuWrite       : in  std_logic;
        CpuRead        : in  std_logic;
        CpuRData       : out std_logic_vector(31 downto 0);
        CpuRValid      : out std_logic;

        -- Churn side: PHYSICAL address, no translation
        ChurnAddr      : in  std_logic_vector(31 downto 0);
        ChurnWData     : in  std_logic_vector(31 downto 0);
        ChurnWrite     : in  std_logic;
        ChurnRead      : in  std_logic;
        ChurnRData     : out std_logic_vector(31 downto 0);
        ChurnRValid    : out std_logic;

        -- Flag Table write port (the Churn Engine's; here, the test's)
        FlagAddr       : in  std_logic_vector(31 downto 0);
        SetFlags       : in  std_logic;
        MovIn          : in  std_logic;
        BuffIn         : in  std_logic;
        Epoch          : in  std_logic;

        -- observation
        PhysAddress    : out std_logic_vector(31 downto 0);
        Mov            : out std_logic;
        Buff           : out std_logic;
        CpuGrant       : out std_logic;
        ChurnGrant     : out std_logic;
        TB_OldKey      : out std_logic_vector(55 downto 0);   -- testbench only
        TB_NewKey      : out std_logic_vector(55 downto 0)    -- testbench only
    );
end entity amtd_mem_top;

architecture structural of amtd_mem_top is
    signal gen_key      : std_logic_vector(55 downto 0);
    signal gen_new      : std_logic;
    signal old_k, new_k : std_logic_vector(55 downto 0);

    signal phys_s       : std_logic_vector(31 downto 0);

    signal cpu_req      : std_logic;
    signal churn_req    : std_logic;
    signal sel_cpu      : std_logic;

    signal ram_addr     : std_logic_vector(18 downto 0);
    signal ram_din      : std_logic_vector(31 downto 0);
    signal ram_we       : std_logic;
    signal ram_re       : std_logic;
    signal ram_dout     : std_logic_vector(31 downto 0);
    signal ram_valid    : std_logic;

    signal owner_cpu    : std_logic := '0';
    signal owner_churn  : std_logic := '0';
begin
    ----------------------------------------------------------------- front end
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
                  PhysAddress => phys_s, Mov => Mov, Buff => Buff);

    ------------------------------------------------------------------ port mux
    -- Minimal stand-in for the Arbiter: CPU has priority, churn takes idle
    -- cycles, nothing protects churn from starvation.
    cpu_req   <= CpuWrite   or CpuRead;
    churn_req <= ChurnWrite or ChurnRead;
    sel_cpu   <= cpu_req;

    ram_addr <= phys_s(20 downto 2)     when sel_cpu = '1' else ChurnAddr(20 downto 2);
    ram_din  <= CpuWData                when sel_cpu = '1' else ChurnWData;
    ram_we   <= CpuWrite                when sel_cpu = '1' else ChurnWrite;
    ram_re   <= CpuRead                 when sel_cpu = '1' else ChurnRead;

    CpuGrant   <= cpu_req;
    ChurnGrant <= churn_req and (not cpu_req);

    ---------------------------------------------------------------------- RAM
    u_ram : entity work.amtd_ram
        generic map (ADDR_BITS => 19, DATA_BITS => 32, MEM_BITS => MEM_BITS)
        port map (clk => clk, Greset => Greset,
                  Address => ram_addr, DataIn => ram_din,
                  WriteEnable => ram_we, ReadEnable => ram_re,
                  Dout => ram_dout, OutValid => ram_valid);

    -------------------------------------------------------------------- demux
    -- The RAM answers one cycle later, so remember who asked. Both masters see
    -- the data bus; only the one that owns the access sees its valid strobe.
    process (clk)
    begin
        if rising_edge(clk) then
            if Greset = '1' then
                owner_cpu   <= '0';
                owner_churn <= '0';
            else
                owner_cpu   <= CpuRead;
                owner_churn <= ChurnRead and (not cpu_req);
            end if;
        end if;
    end process;

    CpuRData    <= ram_dout;
    ChurnRData  <= ram_dout;
    CpuRValid   <= ram_valid and owner_cpu;
    ChurnRValid <= ram_valid and owner_churn;

    PhysAddress <= phys_s;
    TB_OldKey   <= old_k;
    TB_NewKey   <= new_k;
end architecture structural;
