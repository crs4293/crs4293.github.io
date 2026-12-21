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

type state is (Idle, PoolRead, PoolDrain);
signal currentState : state := Idle;

signal poolChannel : unsigned(15 downto 0) := (others => '0');
signal poolRow : unsigned(15 downto 0) := (others => '0');
signal poolColumn : unsigned(15 downto 0) := (others => '0');
signal channelBase : unsigned(15 downto 0) := (others => '0');
signal rowBase : unsigned(15 downto 0) := (others => '0');
signal poolBase : unsigned(15 downto 0) := (others => '0');
signal lowerBase : unsigned(15 downto 0) := (others => '0');
signal poolTap : unsigned(1 downto 0) := (others => '0');
signal lastColumn : unsigned(15 downto 0) := (others => '0');
signal lastRow : unsigned(15 downto 0) := (others => '0');
signal lastChannel : unsigned(15 downto 0) := (others => '0');
signal outCounter : unsigned(15 downto 0) := (others => '0');
signal largest : signed(15 downto 0) := (others => '0');

signal readIssued : std_logic := '0';
signal addrValid : std_logic := '0';
signal readValid : std_logic := '0';
signal bufferValid : std_logic := '0';
signal dataValid : std_logic := '0';
signal bufferFirst : std_logic := '0';
signal bufferLast : std_logic := '0';
signal bufferOut : unsigned(15 downto 0) := (others => '0');
signal atLastColumn : std_logic := '0';
signal atLastRow : std_logic := '0';
signal atLastChannel : std_logic := '0';
signal rowStep : unsigned(15 downto 0) := (others => '0');
signal nextRowBase : unsigned(15 downto 0) := (others => '0');
signal nextRowLower : unsigned(15 downto 0) := (others => '0');
signal nextChannelBase : unsigned(15 downto 0) := (others => '0');
signal nextChannelLower : unsigned(15 downto 0) := (others => '0');
signal issueFirst : std_logic := '0';
signal issueLast : std_logic := '0';
signal issueAddr : unsigned(15 downto 0) := (others => '0');
signal addrFirst : std_logic := '0';
signal addrLast : std_logic := '0';
signal addrOut : unsigned(15 downto 0) := (others => '0');
signal readFirst : std_logic := '0';
signal readLast : std_logic := '0';
signal readOut : unsigned(15 downto 0) := (others => '0');
signal dataFirst : std_logic := '0';
signal dataLast : std_logic := '0';
signal dataOut : unsigned(15 downto 0) := (others => '0');

signal readAddr : unsigned(15 downto 0) := (others => '0');
signal writeEnable : std_logic := '0';
signal writeAddr : unsigned(15 downto 0) := (others => '0');
signal writeData : signed(15 downto 0) := (others => '0');

begin

actReadAddr <= readAddr;
actWe <= writeEnable;
actWriteAddr <= writeAddr;
actWriteData <= writeData;

done <= '1' when currentState = PoolDrain and addrValid = '0' and readValid = '0' and bufferValid = '0' and dataValid = '0' else '0';

process(clk)
    variable current : signed(15 downto 0);
begin
    if rising_edge(clk) then
        writeEnable <= '0';
        
        if rst = '1' then
            currentState <= Idle;
            readIssued <= '0';
            addrValid <= '0';
            readValid <= '0';
            bufferValid <= '0';
            dataValid <= '0';
        else
            addrValid <= readIssued;
            addrFirst <= issueFirst;
            addrLast <= issueLast;
            addrOut <= issueAddr;
            readValid <= addrValid;
            readFirst <= addrFirst;
            readLast <= addrLast;
            readOut <= addrOut;
            bufferValid <= readValid;
            bufferFirst <= readFirst;
            bufferLast <= readLast;
            bufferOut <= readOut;
            dataValid <= bufferValid;
            dataFirst <= bufferFirst;
            dataLast <= bufferLast;
            dataOut <= bufferOut;
            
            if dataValid = '1' then
                if dataFirst = '1' or actReadData > largest then
                    current := actReadData;
                else
                    current := largest;
                end if;
                largest <= current;
                if dataLast = '1' then
                    writeEnable <= '1';
                    writeAddr <= dataOut;
                    writeData <= current;
                end if;
            end if;
            
            case currentState is
                when Idle =>
                    readIssued <= '0';
                    if start = '1' then
                        outCounter <= (others => '0');
                        poolChannel <= (others => '0');
                        poolRow <= (others => '0');
                        poolColumn <= (others => '0');
                        channelBase <= (others => '0');
                        rowBase <= (others => '0');
                        poolBase <= (others => '0');
                        lowerBase <= inWidth;
                        poolTap <= (others => '0');
                        lastColumn <= outWidth - 1;
                        lastRow <= outHeight - 1;
                        lastChannel <= inChannels - 1;
                        rowStep <= shift_left(inWidth, 1);
                        currentState <= PoolRead;
                    end if;
                    
                when PoolRead =>
                    case to_integer(poolTap) is
                        when 0 => readAddr <= poolBase;
                        when 1 => readAddr <= poolBase + 1;
                        when 2 => readAddr <= lowerBase;
                        when others => readAddr <= lowerBase + 1;
                    end case;
                    readIssued <= '1';
                    issueAddr <= outCounter;
                    if poolTap = 0 then
                        issueFirst <= '1';
                    else
                        issueFirst <= '0';
                    end if;
                    if poolTap = 3 then
                        issueLast <= '1';
                    else
                        issueLast <= '0';
                    end if;
                    poolTap <= poolTap + 1;
                    
                    if poolTap = 0 then
                        if poolColumn = lastColumn then
                            atLastColumn <= '1';
                        else
                            atLastColumn <= '0';
                        end if;
                        if poolRow = lastRow then
                            atLastRow <= '1';
                        else
                            atLastRow <= '0';
                        end if;
                        if poolChannel = lastChannel then
                            atLastChannel <= '1';
                        else
                            atLastChannel <= '0';
                        end if;
                        nextRowBase <= rowBase + rowStep;
                        nextChannelBase <= channelBase + inSize;
                    end if;
                    
                    if poolTap = 1 then
                        nextRowLower <= nextRowBase + inWidth;
                        nextChannelLower <= nextChannelBase + inWidth;
                    end if;
                    
                    if poolTap = 3 then
                        outCounter <= outCounter + 1;
                        if atLastColumn = '1' then
                            poolColumn <= (others => '0');
                            if atLastRow = '1' then
                                poolRow <= (others => '0');
                                if atLastChannel = '1' then
                                    currentState <= PoolDrain;
                                else
                                    poolChannel <= poolChannel + 1;
                                    channelBase <= nextChannelBase;
                                    rowBase <= nextChannelBase;
                                    poolBase <= nextChannelBase;
                                    lowerBase <= nextChannelLower;
                                end if;
                            else
                                poolRow <= poolRow + 1;
                                rowBase <= nextRowBase;
                                poolBase <= nextRowBase;
                                lowerBase <= nextRowLower;
                            end if;
                        else
                            poolColumn <= poolColumn + 1;
                            poolBase <= poolBase + 2;
                            lowerBase <= lowerBase + 2;
                        end if;
                    end if;
                    
                when PoolDrain =>
                    readIssued <= '0';
                    issueFirst <= '0';
                    issueLast <= '0';
                    if addrValid = '0' and readValid = '0' and bufferValid = '0' and dataValid = '0' then
                        currentState <= Idle;
                    end if;
            end case;
        end if;
    end if;
end process;

end Behavioral;