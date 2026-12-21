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

type state is (Idle, LoadBias, StartPosition, Multiply, WriteResults, NextPosition);
signal currentState : state := Idle;

signal groupFirst : unsigned(15 downto 0) := (others => '0');
signal numLanes : unsigned(4 downto 0) := (others => '0');
signal groupWeightBase : unsigned(weightAddrWidth-1 downto 0) := (others => '0');
signal groupOutBase : unsigned(15 downto 0) := (others => '0');
signal tap : unsigned(15 downto 0) := (others => '0');
signal biasIndex : unsigned(4 downto 0) := (others => '0');
signal biasReg : LaneVector32 := (others => (others => '0'));
signal writeLane : unsigned(4 downto 0) := (others => '0');
signal writePointer : unsigned(15 downto 0) := (others => '0');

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

signal row : unsigned(15 downto 0) := (others => '0');
signal column : unsigned(15 downto 0) := (others => '0');
signal rowOffset : unsigned(15 downto 0) := (others => '0');
signal outRowOffset : unsigned(15 downto 0) := (others => '0');
signal kernelRow : unsigned(15 downto 0) := (others => '0');
signal kernelColumn : unsigned(15 downto 0) := (others => '0');
signal channelOffset : unsigned(15 downto 0) := (others => '0');
signal kernelRowOffset : unsigned(15 downto 0) := (others => '0');

function requantize(accIn : signed(31 downto 0); shiftBy : unsigned(4 downto 0); reluOn : std_logic)
    return signed is
    variable value : signed(31 downto 0);
begin
    value := accIn;
    if reluOn = '1' and value < 0 then
        value := (others => '0');
    end if;
    value := shift_right(value, to_integer(shiftBy));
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
macLoad <= '1' when currentState = StartPosition else '0';
biases <= biasReg;
actWe <= writeEnable;
actWriteAddr <= writeAddr;
actWriteData <= writeData;
logitWe <= logitWeReg;
logitIndex <= logitIndexReg;
logitData <= logitDataReg;

done <= '1' when currentState = NextPosition and column + 1 = outWidth and row + 1 = outHeight
                 and groupFirst + lanes >= outChannels else '0';

process(clk)
    variable laneIndex : unsigned(15 downto 0);
begin
    if rising_edge(clk) then
        writeEnable <= '0';
        logitWeReg <= '0';
        
        if rst = '1' then
            currentState <= Idle;
            readIssuedReg <= '0';
        else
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
                    if biasIndex >= 1 then
                        biasReg(to_integer(biasIndex) - 1) <= signed(biasReadData);
                    end if;
                    
                    if biasIndex = lanes then
                        if outChannels - groupFirst >= lanes then
                            numLanes <= to_unsigned(lanes, 5);
                        else
                            numLanes <= resize(outChannels - groupFirst, 5);
                        end if;
                        row <= (others => '0');
                        column <= (others => '0');
                        rowOffset <= (others => '0');
                        outRowOffset <= (others => '0');
                        currentState <= StartPosition;
                    end if;
                    
                when StartPosition =>
                    tap <= (others => '0');
                    kernelRow <= (others => '0');
                    kernelColumn <= (others => '0');
                    channelOffset <= (others => '0');
                    kernelRowOffset <= (others => '0');
                    currentState <= Multiply;
                    
                when Multiply =>
                    if tap < taps then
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
                        if readIssuedReg = '0' and pipeBusy = '0' then
                            writeLane <= (others => '0');
                            writePointer <= groupOutBase + outRowOffset + column;
                            currentState <= WriteResults;
                        end if;
                    end if;
                    
                when WriteResults =>
                    if writeLane < numLanes then
                        if isLast = '1' then
                            laneIndex := groupFirst + writeLane;
                            if laneIndex < numLogits then
                                logitWeReg <= '1';
                                logitIndexReg <= laneIndex(3 downto 0);
                                logitDataReg <= acc(to_integer(writeLane));
                            end if;
                        else
                            writeEnable <= '1';
                            writeAddr <= writePointer;
                            writeData <= requantize(acc(to_integer(writeLane)), shiftAmount, relu);
                        end if;
                        writePointer <= writePointer + outSize;
                        writeLane <= writeLane + 1;
                    else
                        currentState <= NextPosition;
                    end if;
                    
                when NextPosition =>
                    if column + 1 = outWidth then
                        column <= (others => '0');
                        if row + 1 = outHeight then
                            if groupFirst + lanes >= outChannels then
                                currentState <= Idle;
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
                            currentState <= StartPosition;
                        end if;
                    else
                        column <= column + 1;
                        currentState <= StartPosition;
                    end if;
                    
            end case;
        end if;
    end if;
end process;

end Behavioral;
