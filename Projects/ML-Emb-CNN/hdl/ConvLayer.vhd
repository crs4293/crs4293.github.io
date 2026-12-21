----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/19/2026 05:40:00 PM
-- Design Name: 
-- Module Name: ConvLayer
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

entity ConvLayer is
--  Port ( );
    Port(
        
        clk : in std_logic;
        rst : in std_logic;
        start : in std_logic;
        
        inWidth : in unsigned(15 downto 0);
        inSize : in unsigned(15 downto 0);
        outHeight : in unsigned(15 downto 0);
        outWidth : in unsigned(15 downto 0);
        outSize : in unsigned(15 downto 0);
        outChannels : in unsigned(15 downto 0);
        taps : in unsigned(15 downto 0);
        weightBase : in unsigned(weightAddrWidth-1 downto 0);
        biasBase : in unsigned(biasAddrWidth-1 downto 0);
        shiftAmount : in unsigned(4 downto 0);
        relu : in std_logic;
        isLast : in std_logic;
        
        actReadAddr : out unsigned(15 downto 0);
        weightAddr : out unsigned(weightAddrWidth-1 downto 0);
        biasAddr : out unsigned(biasAddrWidth-1 downto 0);
        biasReadData : in std_logic_vector(31 downto 0);
        
        readIssued : out std_logic;
        macLoad : out std_logic;
        biases : out LaneVector32;
        acc : in LaneVector32;
        pipeBusy : in std_logic;
        
        actWe : out std_logic;
        actWriteAddr : out unsigned(15 downto 0);
        actWriteData : out signed(15 downto 0);
        logitWe : out std_logic;
        logitIndex : out unsigned(3 downto 0);
        logitData : out signed(31 downto 0);
        
        done : out std_logic
        
    );
end ConvLayer;

architecture Behavioral of ConvLayer is

type state is (Idle, LoadBias, StartPosition, Multiply, NextPosition, Finish);
signal currentState : state := Idle;

signal groupFirst : unsigned(15 downto 0) := (others => '0');
signal numLanes : unsigned(4 downto 0) := (others => '0');
signal lastGroup : std_logic := '0';
signal lastColumn : unsigned(15 downto 0) := (others => '0');
signal lastRow : unsigned(15 downto 0) := (others => '0');
signal atLastColumn : std_logic := '0';
signal atLastRow : std_logic := '0';
signal macLoadReg : std_logic := '0';
signal issuing : std_logic := '0';
signal lastTap : unsigned(15 downto 0) := (others => '0');
signal groupWeightBase : unsigned(weightAddrWidth-1 downto 0) := (others => '0');
signal groupOutBase : unsigned(15 downto 0) := (others => '0');
signal tap : unsigned(15 downto 0) := (others => '0');
signal biasIndex : unsigned(4 downto 0) := (others => '0');
signal biasReg : LaneVector32 := (others => (others => '0'));
signal writeLane : unsigned(4 downto 0) := (others => '0');
signal writePointer : unsigned(15 downto 0) := (others => '0');
signal shadowAcc : LaneVector32 := (others => (others => '0'));
signal writerBusy : std_logic := '0';
signal writerFirst : unsigned(15 downto 0) := (others => '0');
signal writerLanes : unsigned(4 downto 0) := (others => '0');

signal readIssuedReg : std_logic := '0';
signal readAddr : unsigned(15 downto 0) := (others => '0');
signal weightAddrReg : unsigned(weightAddrWidth-1 downto 0) := (others => '0');
signal biasAddrReg : unsigned(biasAddrWidth-1 downto 0) := (others => '0');
signal writeEnable : std_logic := '0';
signal writeAddr : unsigned(15 downto 0) := (others => '0');
signal writeData : signed(15 downto 0) := (others => '0');
signal logitWeReg : std_logic := '0';
signal logitIndexReg : unsigned(3 downto 0) := (others => '0');
signal logitDataReg : signed(31 downto 0) := (others => '0');

signal captureWrite : std_logic := '0';
signal captureLogit : std_logic := '0';
signal captureAddr : unsigned(15 downto 0) := (others => '0');
signal captureIndex : unsigned(3 downto 0) := (others => '0');
signal captureAcc : signed(31 downto 0) := (others => '0');
signal shiftWrite : std_logic := '0';
signal shiftLogit : std_logic := '0';
signal shiftAddr : unsigned(15 downto 0) := (others => '0');
signal shiftIndex : unsigned(3 downto 0) := (others => '0');
signal shiftAcc : signed(31 downto 0) := (others => '0');
signal shifted : signed(31 downto 0) := (others => '0');

signal row : unsigned(15 downto 0) := (others => '0');
signal column : unsigned(15 downto 0) := (others => '0');
signal rowOffset : unsigned(15 downto 0) := (others => '0');
signal outRowOffset : unsigned(15 downto 0) := (others => '0');
signal kernelRow : unsigned(15 downto 0) := (others => '0');
signal kernelColumn : unsigned(15 downto 0) := (others => '0');
signal channelOffset : unsigned(15 downto 0) := (others => '0');
signal kernelRowOffset : unsigned(15 downto 0) := (others => '0');

function reluShift(accIn : signed(31 downto 0); shiftBy : unsigned(4 downto 0); reluOn : std_logic)
    return signed is
    variable value : signed(31 downto 0);
begin
    value := accIn;
    if reluOn = '1' and value < 0 then
        value := (others => '0');
    end if;
    return shift_right(value, to_integer(shiftBy));
end function;

function saturate(value : signed(31 downto 0))
    return signed is
begin
    if value > 32767 then
        return to_signed(32767, 16);
    elsif value < -32768 then
        return to_signed(-32768, 16);
    end if;
    return value(15 downto 0);
end function;

begin

actReadAddr <= readAddr;
weightAddr <= weightAddrReg;
biasAddr <= biasAddrReg;
readIssued <= readIssuedReg;
macLoad <= macLoadReg;
biases <= biasReg;
actWe <= writeEnable;
actWriteAddr <= writeAddr;
actWriteData <= writeData;
logitWe <= logitWeReg;
logitIndex <= logitIndexReg;
logitData <= logitDataReg;

done <= '1' when currentState = Finish and writerBusy = '0' else '0';

process(clk)
    variable laneIndex : unsigned(15 downto 0);
begin
    if rising_edge(clk) then
        writeEnable <= '0';
        logitWeReg <= '0';
        macLoadReg <= '0';
        captureWrite <= '0';
        captureLogit <= '0';
        
        if rst = '1' then
            currentState <= Idle;
            readIssuedReg <= '0';
            writerBusy <= '0';
            shiftWrite <= '0';
            shiftLogit <= '0';
        else
            shiftWrite <= captureWrite;
            shiftLogit <= captureLogit;
            shiftAddr <= captureAddr;
            shiftIndex <= captureIndex;
            shiftAcc <= captureAcc;
            shifted <= reluShift(captureAcc, shiftAmount, relu);
            
            if shiftWrite = '1' then
                writeEnable <= '1';
                writeAddr <= shiftAddr;
                writeData <= saturate(shifted);
            end if;
            
            if shiftLogit = '1' then
                logitWeReg <= '1';
                logitIndexReg <= shiftIndex;
                logitDataReg <= shiftAcc;
            end if;
            
            if writerBusy = '1' then
                if writeLane < writerLanes then
                    captureAcc <= shadowAcc(0);
                    for i in 0 to lanes-2 loop
                        shadowAcc(i) <= shadowAcc(i+1);
                    end loop;
                    captureAddr <= writePointer;
                    laneIndex := writerFirst + writeLane;
                    captureIndex <= laneIndex(3 downto 0);
                    if isLast = '1' then
                        if laneIndex < numLogits then
                            captureLogit <= '1';
                        end if;
                    else
                        captureWrite <= '1';
                    end if;
                    writePointer <= writePointer + outSize;
                    writeLane <= writeLane + 1;
                else
                    writerBusy <= '0';
                end if;
            end if;
            
            case currentState is
                when Idle =>
                    readIssuedReg <= '0';
                    if start = '1' then
                        groupFirst <= (others => '0');
                        groupWeightBase <= weightBase;
                        groupOutBase <= (others => '0');
                        biasIndex <= (others => '0');
                        biasAddrReg <= biasBase;
                        currentState <= LoadBias;
                    end if;
                    
                when LoadBias =>
                    biasAddrReg <= biasAddrReg + 1;
                    biasIndex <= biasIndex + 1;
                    if biasIndex >= 2 then
                        biasReg(to_integer(biasIndex) - 2) <= signed(biasReadData);
                    end if;
                    
                    if biasIndex = lanes + 1 then
                        lastTap <= taps - 1;
                        lastColumn <= outWidth - 1;
                        lastRow <= outHeight - 1;
                        if outChannels - groupFirst >= lanes then
                            numLanes <= to_unsigned(lanes, 5);
                        else
                            numLanes <= resize(outChannels - groupFirst, 5);
                        end if;
                        if outChannels - groupFirst <= lanes then
                            lastGroup <= '1';
                        else
                            lastGroup <= '0';
                        end if;
                        row <= (others => '0');
                        column <= (others => '0');
                        rowOffset <= (others => '0');
                        outRowOffset <= (others => '0');
                        macLoadReg <= '1';
                        currentState <= StartPosition;
                    end if;
                    
                when StartPosition =>
                    tap <= (others => '0');
                    issuing <= '1';
                    if column = lastColumn then
                        atLastColumn <= '1';
                    else
                        atLastColumn <= '0';
                    end if;
                    if row = lastRow then
                        atLastRow <= '1';
                    else
                        atLastRow <= '0';
                    end if;
                    kernelRow <= (others => '0');
                    kernelColumn <= (others => '0');
                    channelOffset <= (others => '0');
                    kernelRowOffset <= (others => '0');
                    currentState <= Multiply;
                    
                when Multiply =>
                    if issuing = '1' then
                        if tap = lastTap then
                            issuing <= '0';
                        end if;
                        readAddr <= rowOffset + column + channelOffset + kernelRowOffset + kernelColumn;
                        weightAddrReg <= groupWeightBase + tap(weightAddrWidth-1 downto 0);
                        readIssuedReg <= '1';
                        tap <= tap + 1;
                        
                        if kernelColumn = 2 then
                            kernelColumn <= (others => '0');
                            if kernelRow = 2 then
                                kernelRow <= (others => '0');
                                kernelRowOffset <= (others => '0');
                                channelOffset <= channelOffset + inSize;
                            else
                                kernelRow <= kernelRow + 1;
                                kernelRowOffset <= kernelRowOffset + inWidth;
                            end if;
                        else
                            kernelColumn <= kernelColumn + 1;
                        end if;
                    else
                        readIssuedReg <= '0';
                        if readIssuedReg = '0' and pipeBusy = '0' and writerBusy = '0' then
                            shadowAcc <= acc;
                            writerBusy <= '1';
                            writerFirst <= groupFirst;
                            writerLanes <= numLanes;
                            writeLane <= (others => '0');
                            writePointer <= groupOutBase + outRowOffset + column;
                            currentState <= NextPosition;
                        end if;
                    end if;
                    
                when NextPosition =>
                    if atLastColumn = '1' then
                        column <= (others => '0');
                        if atLastRow = '1' then
                            if lastGroup = '1' then
                                currentState <= Finish;
                            else
                                groupFirst <= groupFirst + lanes;
                                groupWeightBase <= groupWeightBase + taps(weightAddrWidth-1 downto 0);
                                groupOutBase <= groupOutBase + shift_left(outSize, 4);
                                biasIndex <= (others => '0');
                                biasAddrReg <= biasBase + resize(groupFirst + lanes, biasAddrWidth);
                                currentState <= LoadBias;
                            end if;
                        else
                            row <= row + 1;
                            rowOffset <= rowOffset + inWidth;
                            outRowOffset <= outRowOffset + outWidth;
                            macLoadReg <= '1';
                            currentState <= StartPosition;
                        end if;
                    else
                        column <= column + 1;
                        macLoadReg <= '1';
                        currentState <= StartPosition;
                    end if;
                    
                when Finish =>
                    if writerBusy = '0' then
                        currentState <= Idle;
                    end if;
                    
            end case;
        end if;
    end if;
end process;

end Behavioral;
