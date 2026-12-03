-- =============================================================================
-- stage1_golden_check.vhd  --  Stage 1 proof: the golden model predicts the hardware
-- -----------------------------------------------------------------------------
-- A tiny wrapper, for the waveform only. It puts Ben's Beneš network (through
-- components/address_permutation/benes_addr32.vhd, which uses Michael's switch.vhd) next to the value the
-- Python golden model PREDICTED for the same inputs:
--
--   Addr, Key  -> the hardware -> AddrOut        (the real VHDL)
--   Expected   <- driven by the cocotb test from testbenches/cocotb/golden_model.py
--   Match      =  '1' when AddrOut = Expected, checked on every rising clock edge
--
-- So one GTKWave screen shows the prediction and the hardware side by side.
-- Run: pytest -q -k stage1   (testbenches/cocotb/test_stage1_golden.py)
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;

entity stage1_golden_check is
    port (
        clk      : in  std_logic;
        Addr     : in  std_logic_vector(31 downto 0);   -- program (logical) address
        Key      : in  std_logic_vector(55 downto 0);   -- 56-bit Beneš key
        Expected : in  std_logic_vector(31 downto 0);   -- golden model's prediction
        AddrOut  : out std_logic_vector(31 downto 0);   -- hardware's physical address
        Match    : out std_logic := '0'                 -- 1 = hardware agrees with the model
    );
end entity stage1_golden_check;

architecture rtl of stage1_golden_check is
    signal hw : std_logic_vector(31 downto 0);
begin
    u_benes : entity work.benes_addr32
        port map (clk => clk, Greset => '0', Addr => Addr, Key => Key, AddrOut => hw);
    AddrOut <= hw;
    process (clk) begin                       -- sampled on the clock so the trace has no zero-width glitches
        if rising_edge(clk) then
            if hw = Expected then Match <= '1'; else Match <= '0'; end if;
        end if;
    end process;
end architecture rtl;
