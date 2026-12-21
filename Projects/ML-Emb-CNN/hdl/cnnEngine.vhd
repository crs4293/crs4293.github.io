----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/19/2026 05:40:00 PM
-- Design Name: 
-- Module Name: cnnEngine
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

entity cnnEngine is
--  Port ( );
    Port(
        
        clk : in std_logic;
        rst : in std_logic;
        
        start : in std_logic;
        desc : in DescArray;
        codebook : in CodebookArray;
        
        aReadAddr : out unsigned(actAddrWidth-1 downto 0);
        aReadData : in std_logic_vector(15 downto 0);
        aWe : out std_logic;
        aWriteAddr : out unsigned(actAddrWidth-1 downto 0);
        aWriteData : out std_logic_vector(15 downto 0);
        bReadAddr : out unsigned(actAddrWidth-1 downto 0);
        bReadData : in std_logic_vector(15 downto 0);
        bWe : out std_logic;
        bWriteAddr : out unsigned(actAddrWidth-1 downto 0);
        bWriteData : out std_logic_vector(15 downto 0);
        
        weightReadAddr : out unsigned(weightAddrWidth-1 downto 0);
        weightReadData : in std_logic_vector(63 downto 0);
        
        biasReadAddr : out unsigned(biasAddrWidth-1 downto 0);
        biasReadData : in std_logic_vector(31 downto 0);
        
        busy : out std_logic;
        done : out std_logic;
        logits : out LogitArray;
        pred : out unsigned(3 downto 0)
        
    );
end cnnEngine;

architecture Behavioral of cnnEngine is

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
signal convDone : std_logic;
signal denseDone : std_logic;
signal poolDone : std_logic;
signal argMaxDone : std_logic;

signal convReadAddr : unsigned(15 downto 0);
signal convWeightAddr : unsigned(weightAddrWidth-1 downto 0);
signal convBiasAddr : unsigned(biasAddrWidth-1 downto 0);
signal convReadIssued : std_logic;
signal convMacLoad : std_logic;
signal convBiases : LaneVector32;
signal convWe : std_logic;
signal convWriteAddr : unsigned(15 downto 0);
signal convWriteData : signed(15 downto 0);
signal convLogitWe : std_logic;
signal convLogitIndex : unsigned(3 downto 0);
signal convLogitData : signed(31 downto 0);

signal denseReadAddr : unsigned(15 downto 0);
signal denseWeightAddr : unsigned(weightAddrWidth-1 downto 0);
signal denseBiasAddr : unsigned(biasAddrWidth-1 downto 0);
signal denseReadIssued : std_logic;
signal denseMacLoad : std_logic;
signal denseBiases : LaneVector32;
signal denseWe : std_logic;
signal denseWriteAddr : unsigned(15 downto 0);
signal denseWriteData : signed(15 downto 0);
signal denseLogitWe : std_logic;
signal denseLogitIndex : unsigned(3 downto 0);
signal denseLogitData : signed(31 downto 0);

signal poolReadAddr : unsigned(15 downto 0);
signal poolWe : std_logic;
signal poolWriteAddr : unsigned(15 downto 0);
signal poolWriteData : signed(15 downto 0);

signal isConv : std_logic;
signal isPool : std_logic;
signal macReadIssued : std_logic;
signal macLoad : std_logic;
signal macBiases : LaneVector32;
signal acc : LaneVector32;
signal pipeBusy : std_logic;

signal actReadAddr : unsigned(15 downto 0);
signal weightReadAddrNext : unsigned(weightAddrWidth-1 downto 0);
signal actReadData : signed(15 downto 0);
signal actWe : std_logic;
signal actWriteAddr : unsigned(15 downto 0);
signal actWriteData : signed(15 downto 0);

signal logitsReg : LogitArray := (others => (others => '0'));
signal aReadDataReg : std_logic_vector(15 downto 0) := (others => '0');
signal bReadDataReg : std_logic_vector(15 downto 0) := (others => '0');
signal actReadDataReg : signed(15 downto 0) := (others => '0');
signal weightBuffer : std_logic_vector(63 downto 0) := (others => '0');
signal weightReadDataReg : std_logic_vector(63 downto 0) := (others => '0');
signal biasReadDataReg : std_logic_vector(31 downto 0) := (others => '0');
signal readAddrReg : unsigned(15 downto 0) := (others => '0');
signal weightAddrReg : unsigned(weightAddrWidth-1 downto 0) := (others => '0');
signal aWeReg : std_logic := '0';
signal bWeReg : std_logic := '0';
signal writeAddrReg : unsigned(15 downto 0) := (others => '0');
signal writeDataReg : signed(15 downto 0) := (others => '0');

begin

LayerController1 : entity work.LayerController
port map(
    clk => clk,
    rst => rst,
    start => start,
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

ConvLayer1 : entity work.ConvLayer
port map(
    clk => clk,
    rst => rst,
    start => convStart,
    inWidth => inWidth,
    inSize => inSize,
    outHeight => outHeight,
    outWidth => outWidth,
    outSize => outSize,
    outChannels => outChannels,
    taps => taps,
    weightBase => weightBase,
    biasBase => biasBase,
    shiftAmount => shiftAmount,
    relu => relu,
    isLast => isLast,
    actReadAddr => convReadAddr,
    weightAddr => convWeightAddr,
    biasAddr => convBiasAddr,
    biasReadData => biasReadDataReg,
    readIssued => convReadIssued,
    macLoad => convMacLoad,
    biases => convBiases,
    acc => acc,
    pipeBusy => pipeBusy,
    actWe => convWe,
    actWriteAddr => convWriteAddr,
    actWriteData => convWriteData,
    logitWe => convLogitWe,
    logitIndex => convLogitIndex,
    logitData => convLogitData,
    done => convDone
);

DenseLayer1 : entity work.DenseLayer
port map(
    clk => clk,
    rst => rst,
    start => denseStart,
    outChannels => outChannels,
    taps => taps,
    weightBase => weightBase,
    biasBase => biasBase,
    shiftAmount => shiftAmount,
    relu => relu,
    isLast => isLast,
    actReadAddr => denseReadAddr,
    weightAddr => denseWeightAddr,
    biasAddr => denseBiasAddr,
    biasReadData => biasReadDataReg,
    readIssued => denseReadIssued,
    macLoad => denseMacLoad,
    biases => denseBiases,
    acc => acc,
    pipeBusy => pipeBusy,
    actWe => denseWe,
    actWriteAddr => denseWriteAddr,
    actWriteData => denseWriteData,
    logitWe => denseLogitWe,
    logitIndex => denseLogitIndex,
    logitData => denseLogitData,
    done => denseDone
);

PoolLayer1 : entity work.PoolLayer
port map(
    clk => clk,
    rst => rst,
    start => poolStart,
    inWidth => inWidth,
    inSize => inSize,
    inChannels => inChannels,
    outHeight => outHeight,
    outWidth => outWidth,
    actReadAddr => poolReadAddr,
    actReadData => actReadData,
    actWe => poolWe,
    actWriteAddr => poolWriteAddr,
    actWriteData => poolWriteData,
    done => poolDone
);

isConv <= '1' when layerType = to_unsigned(typeConv, 2) else '0';
isPool <= '1' when layerType = to_unsigned(typePool, 2) else '0';

macReadIssued <= convReadIssued or denseReadIssued;
macLoad <= convMacLoad or denseMacLoad;
macBiases <= convBiases when isConv = '1' else denseBiases;

MacArray1 : entity work.MacArray
port map(
    clk => clk,
    rst => rst,
    readIssued => macReadIssued,
    actReadData => actReadData,
    weightReadData => weightReadDataReg,
    codebook => layerCodebook,
    load => macLoad,
    biases => macBiases,
    acc => acc,
    pipeBusy => pipeBusy
);

ArgMax1 : entity work.ArgMax
port map(
    clk => clk,
    rst => rst,
    start => argMaxStart,
    logits => logitsReg,
    count => outChannels,
    pred => pred,
    done => argMaxDone
);

process(clk)
begin
    if rising_edge(clk) then
        aReadDataReg <= aReadData;
        bReadDataReg <= bReadData;
        if srcIsA = '1' then
            actReadDataReg <= signed(aReadDataReg);
        else
            actReadDataReg <= signed(bReadDataReg);
        end if;
        weightBuffer <= weightReadData;
        weightReadDataReg <= weightBuffer;
        biasReadDataReg <= biasReadData;
        
        readAddrReg <= actReadAddr;
        weightAddrReg <= weightReadAddrNext;
        writeAddrReg <= actWriteAddr;
        writeDataReg <= actWriteData;
        if srcIsA = '1' then
            aWeReg <= '0';
            bWeReg <= actWe;
        else
            aWeReg <= actWe;
            bWeReg <= '0';
        end if;
        
        if convLogitWe = '1' then
            logitsReg(to_integer(convLogitIndex)) <= convLogitData;
        end if;
        if denseLogitWe = '1' then
            logitsReg(to_integer(denseLogitIndex)) <= denseLogitData;
        end if;
    end if;
end process;

logits <= logitsReg;

actReadAddr <= convReadAddr when isConv = '1' else poolReadAddr when isPool = '1' else denseReadAddr;
actWe <= convWe or denseWe or poolWe;
actWriteAddr <= convWriteAddr when isConv = '1' else poolWriteAddr when isPool = '1' else denseWriteAddr;
actWriteData <= convWriteData when isConv = '1' else poolWriteData when isPool = '1' else denseWriteData;
weightReadAddrNext <= convWeightAddr when isConv = '1' else denseWeightAddr;
weightReadAddr <= weightAddrReg;
biasReadAddr <= convBiasAddr when isConv = '1' else denseBiasAddr;

actReadData <= actReadDataReg;

aReadAddr <= readAddrReg(actAddrWidth-1 downto 0);
bReadAddr <= readAddrReg(actAddrWidth-1 downto 0);
aWe <= aWeReg;
bWe <= bWeReg;
aWriteAddr <= writeAddrReg(actAddrWidth-1 downto 0);
bWriteAddr <= writeAddrReg(actAddrWidth-1 downto 0);
aWriteData <= std_logic_vector(writeDataReg);
bWriteData <= std_logic_vector(writeDataReg);

end Behavioral;
