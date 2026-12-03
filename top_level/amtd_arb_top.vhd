-- =============================================================================
-- amtd_arb_top.vhd  --  address path + arbiter + RAM
-- -----------------------------------------------------------------------------
-- amtd_mem_top put the RAM behind the front end but shared it with a minimal
-- priority mux written for the purpose. This replaces that stand-in with the
-- team's real arbiter:
--
--   ProgramAddress --> request_path --> PhysAddress --> cpu_addr  --+
--                      (KeyGen, KeyStorage, Flag Table,             |
--                       Benes x2, Old/New Mux)                      |
--                                                     arbiter_toplevel --> amtd_ram
--   ChurnAddr ---------------------------------------> churn_addr --+
--     (already physical: the churn works below translation)
--
-- The arbiter decides who gets the single-port RAM each transaction: the CPU
-- has priority so a program does not stall for background work, and a watchdog
-- grants the churn a turn once it has waited STARVE_LIMIT cycles, so a churn
-- can always finish.
--
-- THREE SMALL ADAPTATIONS, and they are the only glue in this file:
--   1. The arbiter uses rst_n (active low); everything else here uses Greset
--      (active high, synchronous).
--   2. The arbiter emits ram_en + ram_we; amtd_ram wants separate WriteEnable
--      and ReadEnable.
--   3. churn_controls is a 2-bit vector, not two ports.
--
-- Address layout (32-byte blocks):
--   31:21 base | 20:5 block index (permuted) | 4:2 word | 1:0 byte
--   The arbiter slices addr(20 downto 2) itself -- 19 bits, one 32-bit word
--   each. Bits 1:0 never reach the RAM: picking a byte inside a word happens
--   above this level, and nothing does it yet.
--
-- TB_OldKey / TB_NewKey are TESTBENCH OBSERVATION PORTS ONLY.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;

use work.toplevel_pkg.all;

entity amtd_arb_top is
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
        CpuReq         : in  std_logic;
        CpuWe          : in  std_logic;
        CpuGrant       : out std_logic;
        CpuRData       : out std_logic_vector(31 downto 0);
        CpuRValid      : out std_logic;

        -- Churn side: PHYSICAL address, no translation
        ChurnAddr      : in  std_logic_vector(31 downto 0);
        ChurnWData     : in  std_logic_vector(31 downto 0);
        ChurnReq       : in  std_logic;
        ChurnWe        : in  std_logic;
        ChurnGrant     : out std_logic;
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
        TB_OldKey      : out std_logic_vector(55 downto 0);   -- testbench only
        TB_NewKey      : out std_logic_vector(55 downto 0)    -- testbench only
    );
end entity amtd_arb_top;

architecture structural of amtd_arb_top is
    signal gen_key      : std_logic_vector(55 downto 0);
    signal gen_new      : std_logic;
    signal old_k, new_k : std_logic_vector(55 downto 0);

    signal phys_s       : std_logic_vector(31 downto 0);
    signal rst_n_s      : std_logic;
    signal churn_ctrl_s : std_logic_vector(CHURN_CTRL_WIDTH - 1 downto 0);

    signal ram_en_s     : std_logic;
    signal ram_we_s     : std_logic;
    signal ram_addr_s   : std_logic_vector(RAM_ADDR_WIDTH - 1 downto 0);
    signal ram_wdata_s  : std_logic_vector(31 downto 0);
    signal ram_rdata_s  : std_logic_vector(31 downto 0);
    signal ram_valid_s  : std_logic;
    signal ram_wen_s    : std_logic;
    signal ram_ren_s    : std_logic;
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

    -------------------------------------------------------------------- glue
    rst_n_s <= not Greset;                              -- adaptation 1
    ram_wen_s <= ram_en_s and ram_we_s;                 -- adaptation 2
    ram_ren_s <= ram_en_s and (not ram_we_s);
    churn_ctrl_s(CHURN_REQ_BIT) <= ChurnReq;            -- adaptation 3
    churn_ctrl_s(CHURN_WE_BIT)  <= ChurnWe;

    ----------------------------------------------------------------- arbiter
    u_arb : entity work.arbiter_toplevel
        port map (
            clk            => clk,
            rst_n          => rst_n_s,
            cpu_addr       => phys_s,            -- the TRANSLATED address
            cpu_data       => CpuWData,
            cpu_req        => CpuReq,
            cpu_we         => CpuWe,
            cpu_rdata      => CpuRData,
            cpu_rvalid     => CpuRValid,
            cpu_grant      => CpuGrant,
            churn_addr     => ChurnAddr,         -- already physical
            churn_wdata    => ChurnWData,
            churn_controls => churn_ctrl_s,
            churn_rdata    => ChurnRData,
            churn_rvalid   => ChurnRValid,
            churn_grant    => ChurnGrant,
            ram_en         => ram_en_s,
            ram_we         => ram_we_s,
            ram_addr       => ram_addr_s,
            ram_wdata      => ram_wdata_s,
            ram_rdata      => ram_rdata_s,
            ram_rvalid     => ram_valid_s
        );

    --------------------------------------------------------------------- RAM
    u_ram : entity work.amtd_ram
        generic map (ADDR_BITS => RAM_ADDR_WIDTH, DATA_BITS => 32,
                     MEM_BITS => MEM_BITS)
        port map (
            clk         => clk,
            Greset      => Greset,
            Address     => ram_addr_s,
            DataIn      => ram_wdata_s,
            WriteEnable => ram_wen_s,
            ReadEnable  => ram_ren_s,
            Dout        => ram_rdata_s,
            OutValid    => ram_valid_s
        );

    PhysAddress <= phys_s;
    TB_OldKey   <= old_k;
    TB_NewKey   <= new_k;
end architecture structural;
