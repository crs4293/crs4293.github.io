----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/20/2026 08:15:00 PM
-- Design Name: 
-- Module Name: tbLayerController
-- Project Name:
-- Target Devices: Zybo Z7-10 (xc7z010clg400-1)
-- Tool Versions: Vivado 2026.1
-- Description: 
-- Dependencies:
-- Revision:
-- Additional Comments:
----------------------------------------------------------------------------------


library IEEE;
use IEEE.STD_LOGIC_1164.ALL;

-- Uncomment the following library declaration if using
-- arithmetic functions with Signed or Unsigned values
use IEEE.NUMERIC_STD.ALL;

-- Uncomment the following library declaration if instantiating
-- any Xilinx leaf cells in this code.
--library UNISIM;
--use UNISIM.VComponents.all;

use work.CnnPkg.all;

entity tbLayerController is
--  Port ( );
end tbLayerController;

architecture Behavioral of tbLayerController is

signal clk : std_logic := '0';
signal rst : std_logic := '1';
signal start : std_logic := '0';
signal numLayers : unsigned(3 downto 0) := to_unsigned(5, 4);
signal desc : DescArray := (others => (others => '0'));
signal codebook : CodebookArray := (others => (others => '0'));

signal layerType : unsigned(1 downto 0);
signal inWidth : unsigned(15 downto 0);
signal inChannels : unsigned(15 downto 0);
signal outChannels : unsigned(15 downto 0);
signal inSize : unsigned(15 downto 0);
signal outHeight : unsigned(15 downto 0);
signal outWidth : unsigned(15 downto 0);
signal outSize : unsigned(15 downto 0);
signal taps : unsigned(15 downto 0);
signal shiftAmount : unsigned(4 downto 0);
signal relu : std_logic;
signal weightBase : unsigned(weightAddrWidth-1 downto 0);
signal biasBase : unsigned(biasAddrWidth-1 downto 0);
signal layerCodebook : LaneVector16;
signal isLast : std_logic;
signal srcIsA : std_logic;

signal convStart : std_logic;
signal denseStart : std_logic;
signal poolStart : std_logic;
signal argMaxStart : std_logic;
signal convDone : std_logic := '0';
signal denseDone : std_logic := '0';
signal poolDone : std_logic := '0';
signal argMaxDone : std_logic := '0';
signal busy : std_logic;
signal done : std_logic;
signal finished : boolean := false;

type IntArray is array (natural range <>) of integer;
type LayerTable is array (0 to 4) of IntArray(0 to 4);
constant layers : LayerTable := (
    (typeConv, 28, 28, 1, 8),
    (typePool, 26, 26, 8, 8),
    (typeConv, 13, 13, 8, 16),
    (typePool, 11, 11, 16, 16),
    (typeFc, 5, 5, 16, 10)
);
constant expectedOut : IntArray(0 to 4) := (26, 13, 11, 5, 1);
constant expectedTaps : IntArray(0 to 4) := (9, 0, 72, 0, 400);

begin

clk <= not clk after 5 ns when not finished else '0';

LayerController1 : entity work.LayerController
port map(
    clk => clk,
    rst => rst,
    start => start,
    numLayers => numLayers,
    desc => desc,
    codebook => codebook,
    layerType => layerType,
    inWidth => inWidth,
    inChannels => inChannels,
    outChannels => outChannels,
    inSize => inSize,
    outHeight => outHeight,
    outWidth => outWidth,
    outSize => outSize,
    taps => taps,
    shiftAmount => shiftAmount,
    relu => relu,
    weightBase => weightBase,
    biasBase => biasBase,
    layerCodebook => layerCodebook,
    isLast => isLast,
    srcIsA => srcIsA,
    convStart => convStart,
    denseStart => denseStart,
    poolStart => poolStart,
    argMaxStart => argMaxStart,
    convDone => convDone,
    denseDone => denseDone,
    poolDone => poolDone,
    argMaxDone => argMaxDone,
    busy => busy,
    done => done
);

fakeLayers : process
begin
    convDone <= '0';
    poolDone <= '0';
    denseDone <= '0';
    wait until rising_edge(clk) and (convStart = '1' or poolStart = '1' or denseStart = '1');
    for i in 1 to 4 loop
        wait until rising_edge(clk);
    end loop;
    if layerType = to_unsigned(typeConv, 2) then
        convDone <= '1';
    elsif layerType = to_unsigned(typePool, 2) then
        poolDone <= '1';
    else
        denseDone <= '1';
    end if;
    wait until rising_edge(clk);
end process;

argMaxModel : process
begin
    wait until rising_edge(clk) and argMaxStart = '1';
    wait until rising_edge(clk);
    wait until rising_edge(clk);
    argMaxDone <= '1';
    wait until rising_edge(clk);
    argMaxDone <= '0';
end process;

stimulus : process
    variable errors : integer := 0;
    variable layerNum : integer := 0;
    variable expectA : std_logic := '1';
begin
    for l in 0 to 4 loop
        for f in 0 to 4 loop
            desc(l * 16 + f) <= to_unsigned(layers(l)(f), 32);
        end loop;
        desc(l * 16 + fieldFlags) <= to_unsigned(1, 32);
    end loop;
    wait for 20 ns;
    rst <= '0';
    wait until rising_edge(clk);
    start <= '1';
    wait until rising_edge(clk);
    start <= '0';
    
    for l in 0 to 4 loop
        wait until rising_edge(clk) and (convStart = '1' or poolStart = '1' or denseStart = '1');
        wait until rising_edge(clk);
        if to_integer(outHeight) = expectedOut(l) and to_integer(outWidth) = expectedOut(l)
           and (expectedTaps(l) = 0 or to_integer(taps) = expectedTaps(l)) and srcIsA = expectA then
            report "PASS layer " & integer'image(l) & ": type " & integer'image(to_integer(layerType))
                   & ", output " & integer'image(to_integer(outHeight)) & "x" & integer'image(to_integer(outWidth))
                   & ", taps " & integer'image(to_integer(taps));
        else
            errors := errors + 1;
            report "FAIL layer " & integer'image(l) & ": output " & integer'image(to_integer(outHeight))
                   & "x" & integer'image(to_integer(outWidth)) & ", taps " & integer'image(to_integer(taps))
                   severity error;
        end if;
        expectA := not expectA;
    end loop;
    
    wait until rising_edge(clk) and done = '1';
    report "PASS controller reached Finished after all 5 layers and the argmax";
    
    if errors = 0 then
        report "ALL TESTS PASSED";
    else
        report integer'image(errors) & " LAYER(S) WRONG" severity error;
    end if;
    wait for 40 ns;
    finished <= true;
    wait;
end process;

end Behavioral;
