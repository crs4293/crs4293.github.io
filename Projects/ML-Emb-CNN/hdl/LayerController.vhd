----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/19/2026 05:40:00 PM
-- Design Name: 
-- Module Name: LayerController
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

entity LayerController is
--  Port ( );
    Port(
        
        clk : in std_logic;
        rst : in std_logic;
        start : in std_logic;
        desc : in DescArray;
        codebook : in CodebookArray;
        
        layerType : out unsigned(1 downto 0);
        inWidth : out unsigned(15 downto 0);
        inChannels : out unsigned(15 downto 0);
        outChannels : out unsigned(15 downto 0);
        inSize : out unsigned(15 downto 0);
        outHeight : out unsigned(15 downto 0);
        outWidth : out unsigned(15 downto 0);
        outSize : out unsigned(15 downto 0);
        taps : out unsigned(15 downto 0);
        shiftAmount : out unsigned(4 downto 0);
        relu : out std_logic;
        weightBase : out unsigned(weightAddrWidth-1 downto 0);
        biasBase : out unsigned(biasAddrWidth-1 downto 0);
        layerCodebook : out LaneVector16;
        isLast : out std_logic;
        srcIsA : out std_logic;
        
        convStart : out std_logic;
        denseStart : out std_logic;
        poolStart : out std_logic;
        argMaxStart : out std_logic;
        convDone : in std_logic;
        denseDone : in std_logic;
        poolDone : in std_logic;
        argMaxDone : in std_logic;
        
        busy : out std_logic;
        done : out std_logic
        
    );
end LayerController;

architecture Behavioral of LayerController is

type state is (Idle, LoadLayer, StartLayer, RunLayer, Flush, LayerDone, RunArgMax, Finished);
signal currentState : state := Idle;

signal layer : unsigned(3 downto 0) := (others => '0');
signal srcIsAReg : std_logic := '1';
signal isLastReg : std_logic := '0';
signal layerTypeReg : unsigned(1 downto 0) := (others => '0');
signal inWidthReg : unsigned(15 downto 0) := (others => '0');
signal inChannelsReg : unsigned(15 downto 0) := (others => '0');
signal outChannelsReg : unsigned(15 downto 0) := (others => '0');
signal inSizeReg : unsigned(15 downto 0) := (others => '0');
signal outHeightReg : unsigned(15 downto 0) := (others => '0');
signal outWidthReg : unsigned(15 downto 0) := (others => '0');
signal outSizeReg : unsigned(15 downto 0) := (others => '0');
signal tapsReg : unsigned(15 downto 0) := (others => '0');
signal shiftReg : unsigned(4 downto 0) := (others => '0');
signal reluReg : std_logic := '0';
signal weightBaseReg : unsigned(weightAddrWidth-1 downto 0) := (others => '0');
signal biasBaseReg : unsigned(biasAddrWidth-1 downto 0) := (others => '0');
signal codebookReg : LaneVector16 := (others => (others => '0'));

signal isConv : std_logic;
signal isPool : std_logic;
signal layerDoneIn : std_logic;
signal layerDoneReg : std_logic := '0';

function descField(descTable : DescArray; layerNum : unsigned(3 downto 0); field : integer)
    return unsigned is
begin
    return descTable(to_integer(layerNum) * 16 + field);
end function;

begin

layerType <= layerTypeReg;
inWidth <= inWidthReg;
inChannels <= inChannelsReg;
outChannels <= outChannelsReg;
inSize <= inSizeReg;
outHeight <= outHeightReg;
outWidth <= outWidthReg;
outSize <= outSizeReg;
taps <= tapsReg;
shiftAmount <= shiftReg;
relu <= reluReg;
weightBase <= weightBaseReg;
biasBase <= biasBaseReg;
layerCodebook <= codebookReg;
isLast <= isLastReg;
srcIsA <= srcIsAReg;

isConv <= '1' when layerTypeReg = to_unsigned(typeConv, 2) else '0';
isPool <= '1' when layerTypeReg = to_unsigned(typePool, 2) else '0';

convStart <= '1' when currentState = StartLayer and isConv = '1' else '0';
poolStart <= '1' when currentState = StartLayer and isPool = '1' else '0';
denseStart <= '1' when currentState = StartLayer and isConv = '0' and isPool = '0' else '0';
argMaxStart <= '1' when currentState = LayerDone and isLastReg = '1' else '0';

layerDoneIn <= convDone when isConv = '1' else poolDone when isPool = '1' else denseDone;

busy <= '0' when currentState = Idle or currentState = Finished else '1';
done <= '1' when currentState = Finished else '0';

process(clk)
    variable index : integer range 0 to netLayers-1;
begin
    if rising_edge(clk) then
        layerDoneReg <= layerDoneIn;
        
        if rst = '1' then
            currentState <= Idle;
        else
            case currentState is
                when Idle | Finished =>
                    if start = '1' then
                        layer <= (others => '0');
                        srcIsAReg <= '1';
                        currentState <= LoadLayer;
                    end if;
                    
                when LoadLayer =>
                    index := to_integer(layer);
                    layerTypeReg <= to_unsigned(netType(index), 2);
                    inWidthReg <= to_unsigned(netInWidth(index), 16);
                    inChannelsReg <= to_unsigned(netInChannels(index), 16);
                    outChannelsReg <= to_unsigned(netOutChannels(index), 16);
                    inSizeReg <= to_unsigned(netInSize(index), 16);
                    outHeightReg <= to_unsigned(netOutHeight(index), 16);
                    outWidthReg <= to_unsigned(netOutWidth(index), 16);
                    outSizeReg <= to_unsigned(netOutSize(index), 16);
                    tapsReg <= to_unsigned(netTaps(index), 16);
                    shiftReg <= descField(desc, layer, fieldShift)(4 downto 0);
                    reluReg <= descField(desc, layer, fieldFlags)(0);
                    weightBaseReg <= descField(desc, layer, fieldWeightBase)(weightAddrWidth-1 downto 0);
                    biasBaseReg <= descField(desc, layer, fieldBiasBase)(biasAddrWidth-1 downto 0);
                    
                    for i in 0 to 15 loop
                        codebookReg(i) <= codebook(to_integer(layer) * 16 + i);
                    end loop;
                    
                    if layer = netLayers - 1 then
                        isLastReg <= '1';
                    else
                        isLastReg <= '0';
                    end if;
                    currentState <= StartLayer;
                    
                when StartLayer =>
                    currentState <= RunLayer;
                    
                when RunLayer =>
                    if layerDoneReg = '1' then
                        currentState <= Flush;
                    end if;
                    
                when Flush =>
                    currentState <= LayerDone;
                    
                when LayerDone =>
                    if isLastReg = '1' then
                        currentState <= RunArgMax;
                    else
                        layer <= layer + 1;
                        srcIsAReg <= not srcIsAReg;
                        currentState <= LoadLayer;
                    end if;
                    
                when RunArgMax =>
                    if argMaxDone = '1' then
                        currentState <= Finished;
                    end if;
            end case;
        end if;
    end if;
end process;

end Behavioral;