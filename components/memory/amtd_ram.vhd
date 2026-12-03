-- =============================================================================
-- amtd_ram.vhd  --  RAM for the AMTD memory controller (CEG4912 Group 3)
-- -----------------------------------------------------------------------------
-- Interface from the team's system diagram (Nov 25): the Arbiter drives
-- ram_addr / ram_wdata / ram_we and receives ram_rdata / ram_rValid.
--
-- Ports
--   clk          : clock, everything happens on the rising edge
--   Greset       : global reset, active HIGH, synchronous. Clears OutValid and
--                  the read register and blocks writes. It does NOT erase the
--                  stored words (clearing them all would stop Vivado from
--                  using block RAM).
--   Address      : WORD address (ADDR_BITS wide, 19 on the diagram). One
--                  address = one DATA_BITS-wide word = one 32-bit BLOCK.
--                  Team address contract (Dec 2): Address = Index & Block,
--                    Address(18 downto 3) = Index : 16-bit line number (65,536 lines)
--                    Address(2 downto 0)  = Block : which of the 8 blocks in the line
--                  A line = 8 blocks x 4 bytes = 32 bytes, so 19 bits cover 2 MB.
--                  The Arbiter takes it from the 32-bit byte address as
--                  addr(20 downto 2); the Beneš networks permute only the Index.
--   DataIn       : write data (32 bits)
--   WriteEnable  : '1' at a rising edge writes DataIn to Address.
--   ReadEnable   : '1' at a rising edge (with WriteEnable = '0') reads Address.
--                  Crossed out on the Dec 2 diagram, but REQUIRED with Satveer's
--                  Arbiter: wire its ram_en here (ram_en and not ram_we). Left
--                  at its default '1', the RAM reads every cycle, OutValid is
--                  already '1' when the Arbiter starts waiting, and the Arbiter
--                  takes the previous read's data (run_system.sh --diagram-ram:
--                  1,999 of 2,000 read-backs wrong). The default only keeps
--                  stand-alone tests simple.
--   Dout         : read data, valid the cycle after the read (1-cycle latency);
--                  holds its value until the next read
--   OutValid     : '1' for one cycle when Dout holds data from a read made at
--                  the previous edge; '0' after writes and idle cycles
--
-- Generics
--   ADDR_BITS : width of Address (19 on the diagram)
--   DATA_BITS : width of DataIn / Dout (32 on the diagram)
--   MEM_BITS  : how many low address bits are actually stored, so the RAM can
--               be made smaller than the address space. 2**MEM_BITS words.
--               19 -> 524,288 words x 32 bit = 2 MB (16 Mbit): fine in
--               simulation, too big for Artix-7 block RAM (35T: 1.8 Mbit,
--               100T: 4.9 Mbit). On the FPGA use 15 (35T) or 17 (100T).
--
-- Plain VHDL-93 so GHDL, NVC and Vivado all accept it.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity amtd_ram is
    generic (
        ADDR_BITS : positive := 19;
        DATA_BITS : positive := 32;
        MEM_BITS  : positive := 19
    );
    port (
        clk         : in  std_logic;
        Greset      : in  std_logic;
        Address     : in  std_logic_vector(ADDR_BITS - 1 downto 0);
        DataIn      : in  std_logic_vector(DATA_BITS - 1 downto 0);
        WriteEnable : in  std_logic;
        ReadEnable  : in  std_logic := '1';
        Dout        : out std_logic_vector(DATA_BITS - 1 downto 0);
        OutValid    : out std_logic
    );
end entity amtd_ram;

architecture rtl of amtd_ram is

    -- Named constant for the depth: strict VHDL-93 rejects "2 ** MEM_BITS - 1"
    -- directly as an array bound (universal integer), so GHDL --std=93 failed.
    constant DEPTH : positive := 2 ** MEM_BITS;     -- words actually stored

    subtype word_t is std_logic_vector(DATA_BITS - 1 downto 0);
    type    mem_t  is array (0 to DEPTH - 1) of word_t;

    signal mem     : mem_t   := (others => (others => '0'));
    signal rd_data : word_t  := (others => '0');
    signal valid   : std_logic := '0';
    signal idx     : natural range 0 to DEPTH - 1;

begin

    assert MEM_BITS <= ADDR_BITS
        report "amtd_ram: MEM_BITS must be <= ADDR_BITS" severity failure;

    idx <= to_integer(unsigned(Address(MEM_BITS - 1 downto 0)));

    process (clk)
    begin
        if rising_edge(clk) then
            if Greset = '1' then
                rd_data <= (others => '0');
                valid   <= '0';
            elsif WriteEnable = '1' then
                mem(idx) <= DataIn;
                valid    <= '0';
            elsif ReadEnable = '1' then
                rd_data <= mem(idx);
                valid   <= '1';
            else
                valid   <= '0';
            end if;
        end if;
    end process;

    Dout     <= rd_data;
    OutValid <= valid;

end architecture rtl;
