-- =============================================================================
-- key_storage.vhd  --  "KeyStorage" (Old | New key registers), CEG4912 Group 3
-- -----------------------------------------------------------------------------
-- Holds the two Beneš keys the controller needs while a churn is running:
--   OldKey -> the "Old" Beneš network (blocks the churn has NOT moved yet)
--   NewKey -> the "New" Beneš network (blocks the churn HAS moved)
--
-- Shift = '1' at a rising edge (driven by KeyGen's NewKey pulse):
--     OldKey <= NewKey     (the current key becomes the old one)
--     NewKey <= KeyIn      (the freshly generated key becomes the new one)
-- Otherwise both registers hold.
--
-- Greset (active HIGH, synchronous) clears both keys to zero. A zero key makes
-- the Beneš network pass addresses straight through, so after reset Old and
-- New give the same mapping and the Mov flags don't matter until the first
-- churn loads a real key. Keys are never readable by software: there is no
-- path from these registers to the CPU data bus.
-- =============================================================================
library ieee;
use ieee.std_logic_1164.all;

entity key_storage is
    generic (
        KEY_BITS : positive := 56
    );
    port (
        clk    : in  std_logic;
        Greset : in  std_logic;
        Shift  : in  std_logic;
        KeyIn  : in  std_logic_vector(KEY_BITS - 1 downto 0);
        OldKey : out std_logic_vector(KEY_BITS - 1 downto 0);
        NewKey : out std_logic_vector(KEY_BITS - 1 downto 0)
    );
end entity key_storage;

architecture rtl of key_storage is
    signal old_r : std_logic_vector(KEY_BITS - 1 downto 0) := (others => '0');
    signal new_r : std_logic_vector(KEY_BITS - 1 downto 0) := (others => '0');
begin
    process (clk)
    begin
        if rising_edge(clk) then
            if Greset = '1' then
                old_r <= (others => '0');
                new_r <= (others => '0');
            elsif Shift = '1' then
                old_r <= new_r;
                new_r <= KeyIn;
            end if;
        end if;
    end process;

    OldKey <= old_r;
    NewKey <= new_r;
end architecture rtl;
