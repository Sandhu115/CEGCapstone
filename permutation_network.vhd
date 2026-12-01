library ieee;
use ieee.std_logic_1164.all;

entity permutation_network is
    port( 
        logical_address  : in  STD_LOGIC_VECTOR(31 downto 0);
        key              : in  STD_LOGIC_VECTOR(55 downto 0);
        physical_address : out STD_LOGIC_VECTOR(31 downto 0)
    );
end entity permutation_network;

architecture dflt of permutation_network is
    signal stage_0, stage_1, stage_2, stage_3, stage_4, stage_5, stage_6, stage_7 : STD_LOGIC_VECTOR(15 downto 0);

    component switch
        port( 
            x   : in  STD_LOGIC_VECTOR(1 downto 0);
            sel : in  STD_LOGIC;
            y   : out STD_LOGIC_VECTOR(1 downto 0)
        );
    end component switch;

begin

    -- Stage 0: 16-bit unshuffle
    gen_stage_0: for i in 0 to 7 generate
        sw_inst: switch
            port map (
                x(0) => stage_0(2*i),
                x(1) => stage_0(2*i + 1),
                sel  => key(i),
                y(0) => stage_1(i),
                y(1) => stage_1(i + 8)
            );
    end generate gen_stage_0;

    -- Stage 1: two 8-bit unshuffles
    gen_stage_1_subnets: for g in 0 to 1 generate
        gen_stage_1_switches: for i in 0 to 3 generate
            sw_inst: switch
                port map (
                    x(0) => stage_1(8*g + 2*i),
                    x(1) => stage_1(8*g + 2*i + 1),
                    sel  => key(8 + 4*g + i),
                    y(0) => stage_2(8*g + i),
                    y(1) => stage_2(8*g + i + 4)
                );
        end generate gen_stage_1_switches;
    end generate gen_stage_1_subnets;

    -- Stage 2: four 4-bit unshuffles
    gen_stage_2_subnets: for g in 0 to 3 generate
        gen_stage_2_switches: for i in 0 to 1 generate
            sw_inst: switch
                port map (
                    x(0) => stage_2(4*g + 2*i),
                    x(1) => stage_2(4*g + 2*i + 1),
                    sel  => key(16 + 2*g + i),
                    y(0) => stage_3(4*g + i),
                    y(1) => stage_3(4*g + i + 2)
                );
        end generate gen_stage_2_switches;
    end generate gen_stage_2_subnets;

    -- Stage 3: center stage (straight)
    gen_stage_3: for i in 0 to 7 generate
        sw_inst: switch
            port map (
                x(0) => stage_3(2*i),
                x(1) => stage_3(2*i + 1),
                sel  => key(24 + i),
                y(0) => stage_4(2*i),
                y(1) => stage_4(2*i + 1)
            );
    end generate gen_stage_3;

    -- Stage 4: four 4-bit shuffles (mirror of Stage 2)
    gen_stage_4_subnets: for g in 0 to 3 generate
        gen_stage_4_switches: for i in 0 to 1 generate
            sw_inst: switch
                port map (
                    x(0) => stage_4(4*g + i),
                    x(1) => stage_4(4*g + i + 2),
                    sel  => key(32 + 2*g + i),
                    y(0) => stage_5(4*g + 2*i),
                    y(1) => stage_5(4*g + 2*i + 1)
                );
        end generate gen_stage_4_switches;
    end generate gen_stage_4_subnets;

    -- Stage 5: two 8-bit shuffles (mirror of Stage 1)
    gen_stage_5_subnets: for g in 0 to 1 generate
        gen_stage_5_switches: for i in 0 to 3 generate
            sw_inst: switch
                port map (
                    x(0) => stage_5(8*g + i),
                    x(1) => stage_5(8*g + i + 4),
                    sel  => key(40 + 4*g + i),
                    y(0) => stage_6(8*g + 2*i),
                    y(1) => stage_6(8*g + 2*i + 1)
                );
        end generate gen_stage_5_switches;
    end generate gen_stage_5_subnets;

    -- Stage 6: 16-bit shuffle (mirror of Stage 0)
    gen_stage_6: for i in 0 to 7 generate
        sw_inst: switch
            port map (
                x(0) => stage_6(i),
                x(1) => stage_6(i + 8),
                sel  => key(48 + i),
                y(0) => stage_7(2*i),
                y(1) => stage_7(2*i + 1)
            );
    end generate gen_stage_6;

    stage_0 <= logical_address(21 downto 6);

    physical_address(31 downto 22) <= logical_address(31 downto 22);
    physical_address(21 downto 6)  <= stage_7;
    physical_address(5 downto 0)   <= logical_address(5 downto 0);

end architecture dflt;