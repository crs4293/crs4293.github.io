----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/19/2026 05:40:00 PM
-- Design Name: 
-- Module Name: PoolLayer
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

entity PoolLayer is
--  Port ( );
    Port(
        
        clk : in std_logic;
        rst : in std_logic;
        start : in std_logic;
        
        inWidth : in unsigned(15 downto 0);
        inSize : in unsigned(15 downto 0);
        inChannels : in unsigned(15 downto 0);
        outHeight : in unsigned(15 downto 0);
        outWidth : in unsigned(15 downto 0);
        
        actReadAddr : out unsigned(15 downto 0);
        actReadData : in signed(15 downto 0);
        actWe : out std_logic;
        actWriteAddr : out unsigned(15 downto 0);
        actWriteData : out signed(15 downto 0);
        
        done : out std_logic
        
    );
end PoolLayer;

architecture Behavioral of PoolLayer is

type state is (Idle, PoolStart, PoolRead, PoolWrite);
signal currentState : state := Idle;

signal poolChannel : unsigned(15 downto 0) := (others => '0');
signal poolRow : unsigned(15 downto 0) := (others => '0');
signal poolColumn : unsigned(15 downto 0) := (others => '0');
signal poolChannelBase : unsigned(15 downto 0) := (others => '0');
signal poolRowOffset : unsigned(15 downto 0) := (others => '0');
signal poolTap : unsigned(2 downto 0) := (others => '0');
signal largest : signed(15 downto 0) := (others => '0');
signal outCounter : unsigned(15 downto 0) := (others => '0');

signal readIssued : std_logic := '0';
signal dataValid : std_logic := '0';
signal readAddr : unsigned(15 downto 0) := (others => '0');
signal writeEnable : std_logic := '0';
signal writeAddr : unsigned(15 downto 0) := (others => '0');
signal writeData : signed(15 downto 0) := (others => '0');

begin

actReadAddr <= readAddr;
actWe <= writeEnable;
actWriteAddr <= writeAddr;
actWriteData <= writeData;

done <= '1' when currentState = PoolWrite and poolColumn + 1 = outWidth
                 and poolRow + 1 = outHeight and poolChannel + 1 = inChannels else '0';

process(clk)
begin
    if rising_edge(clk) then
        writeEnable <= '0';
        
        if rst = '1' then
            currentState <= Idle;
            readIssued <= '0';
            dataValid <= '0';
        else
            dataValid <= readIssued;
            
            case currentState is
                when Idle =>
                    readIssued <= '0';
                    if start = '1' then
                        outCounter <= (others => '0');
                        poolChannel <= (others => '0');
                        poolRow <= (others => '0');
                        poolColumn <= (others => '0');
                        poolChannelBase <= (others => '0');
                        poolRowOffset <= (others => '0');
                        currentState <= PoolStart;
                    end if;
                    
                when PoolStart =>
                    poolTap <= (others => '0');
                    largest <= to_signed(-32768, 16);
                    currentState <= PoolRead;
                    
                when PoolRead =>
                    if poolTap < 4 then
                        case to_integer(poolTap) is
                            when 0 => readAddr <= poolChannelBase + poolRowOffset + shift_left(poolColumn, 1);
                            when 1 => readAddr <= poolChannelBase + poolRowOffset + shift_left(poolColumn, 1) + 1;
                            when 2 => readAddr <= poolChannelBase + poolRowOffset + shift_left(poolColumn, 1) + inWidth;
                            when others => readAddr <= poolChannelBase + poolRowOffset + shift_left(poolColumn, 1) + inWidth + 1;
                        end case;
                        readIssued <= '1';
                        poolTap <= poolTap + 1;
                    else
                        readIssued <= '0';
                    end if;
                    
                    if dataValid = '1' and actReadData > largest then
                        largest <= actReadData;
                    end if;
                    
                    if poolTap = 4 and readIssued = '0' and dataValid = '0' then
                        currentState <= PoolWrite;
                    end if;
                    
                when PoolWrite =>
                    writeEnable <= '1';
                    writeAddr <= outCounter;
                    writeData <= largest;
                    outCounter <= outCounter + 1;
                    
                    if poolColumn + 1 = outWidth then
                        poolColumn <= (others => '0');
                        if poolRow + 1 = outHeight then
                            poolRow <= (others => '0');
                            poolRowOffset <= (others => '0');
                            if poolChannel + 1 = inChannels then
                                currentState <= Idle;
                            else
                                poolChannel <= poolChannel + 1;
                                poolChannelBase <= poolChannelBase + inSize;
                                currentState <= PoolStart;
                            end if;
                        else
                            poolRow <= poolRow + 1;
                            poolRowOffset <= poolRowOffset + shift_left(inWidth, 1);
                            currentState <= PoolStart;
                        end if;
                    else
                        poolColumn <= poolColumn + 1;
                        currentState <= PoolStart;
                    end if;
            end case;
        end if;
    end if;
end process;

end Behavioral;
