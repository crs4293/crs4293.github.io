----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/20/2026 08:15:00 PM
-- Design Name: 
-- Module Name: tbArgMax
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

entity tbArgMax is
--  Port ( );
end tbArgMax;

architecture Behavioral of tbArgMax is

signal clk : std_logic := '0';
signal rst : std_logic := '1';
signal start : std_logic := '0';
signal logits : LogitArray := (others => (others => '0'));
signal count : unsigned(15 downto 0) := to_unsigned(10, 16);
signal pred : unsigned(3 downto 0);
signal done : std_logic;
signal finished : boolean := false;

type IntArray is array (0 to 9) of integer;

begin

clk <= not clk after 5 ns when not finished else '0';

ArgMax1 : entity work.ArgMax
port map(
    clk => clk,
    rst => rst,
    start => start,
    logits => logits,
    count => count,
    pred => pred,
    done => done
);

stimulus : process
    variable errors : integer := 0;
    
    procedure runCase(values : IntArray; expected : integer; name : string) is
    begin
        for i in 0 to 9 loop
            logits(i) <= to_signed(values(i), 32);
        end loop;
        wait until rising_edge(clk);
        start <= '1';
        wait until rising_edge(clk);
        start <= '0';
        wait until rising_edge(clk) and done = '1';
        wait until rising_edge(clk);
        if to_integer(pred) = expected then
            report "PASS " & name & ": predicted " & integer'image(to_integer(pred));
        else
            errors := errors + 1;
            report "FAIL " & name & ": predicted " & integer'image(to_integer(pred))
                   & ", expected " & integer'image(expected) severity error;
        end if;
        wait for 30 ns;
    end procedure;
    
begin
    wait for 20 ns;
    rst <= '0';
    wait for 20 ns;
    
    runCase((10, 20, 30, 40, 50, 60, 70, 80, 900, 100), 8, "largest is digit 8");
    runCase((-5, -9, -1, -7, -3, -8, -2, -6, -4, -10), 2, "all negative, largest is digit 2");
    runCase((7, 3, 7, 1, 0, 2, 7, 4, 5, 6), 0, "tie between 0, 2 and 6 keeps the first");
    
    if errors = 0 then
        report "ALL TESTS PASSED";
    else
        report integer'image(errors) & " TEST(S) FAILED" severity error;
    end if;
    finished <= true;
    wait;
end process;

end Behavioral;
