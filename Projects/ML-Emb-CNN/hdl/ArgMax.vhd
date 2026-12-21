----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/19/2026 05:40:00 PM
-- Design Name: 
-- Module Name: ArgMax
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

entity ArgMax is
--  Port ( );
    Port(
        
        clk : in std_logic;
        rst : in std_logic;
        start : in std_logic;
        logits : in LogitArray;
        count : in unsigned(15 downto 0);
        
        pred : out unsigned(3 downto 0);
        done : out std_logic
        
    );
end ArgMax;

architecture Behavioral of ArgMax is

type state is (Idle, Searching);
signal currentState : state := Idle;

signal index : unsigned(4 downto 0) := (others => '0');
signal limit : unsigned(4 downto 0) := (others => '0');
signal best : signed(31 downto 0) := (others => '0');
signal predReg : unsigned(3 downto 0) := (others => '0');
signal candidate : signed(31 downto 0) := (others => '0');
signal candidateIndex : unsigned(3 downto 0) := (others => '0');
signal candidateValid : std_logic := '0';

begin

pred <= predReg;
done <= '1' when currentState = Searching and index >= limit and candidateValid = '0' else '0';

process(clk)
begin
    if rising_edge(clk) then
        if rst = '1' then
            currentState <= Idle;
            predReg <= (others => '0');
            candidateValid <= '0';
        else
            case currentState is
                when Idle =>
                    candidateValid <= '0';
                    if start = '1' then
                        index <= to_unsigned(1, 5);
                        if count < numLogits then
                            limit <= count(4 downto 0);
                        else
                            limit <= to_unsigned(numLogits, 5);
                        end if;
                        best <= logits(0);
                        predReg <= (others => '0');
                        currentState <= Searching;
                    end if;
                    
                when Searching =>
                    candidateValid <= '0';
                    if index < limit then
                        candidate <= logits(to_integer(index(3 downto 0)));
                        candidateIndex <= index(3 downto 0);
                        candidateValid <= '1';
                        index <= index + 1;
                    end if;
                    
                    if candidateValid = '1' and candidate > best then
                        best <= candidate;
                        predReg <= candidateIndex;
                    end if;
                    
                    if index >= limit and candidateValid = '0' then
                        currentState <= Idle;
                    end if;
            end case;
        end if;
    end if;
end process;

end Behavioral;