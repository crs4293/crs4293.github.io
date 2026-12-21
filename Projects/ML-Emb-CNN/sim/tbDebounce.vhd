----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/20/2026 08:15:00 PM
-- Design Name: 
-- Module Name: tbDebounce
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

entity tbDebounce is
--  Port ( );
end tbDebounce;

architecture Behavioral of tbDebounce is

signal clk : std_logic := '0';
signal button : std_logic := '0';
signal clean : std_logic;
signal presses : integer := 0;
signal releases : integer := 0;
signal cleanPrev : std_logic := '0';
signal finished : boolean := false;

begin

clk <= not clk after 5 ns when not finished else '0';

Debounce1 : entity work.debounce
generic map(
    stableCycles => 6
)
port map(
    clk => clk,
    btnSignal => button,
    cleanOut => clean
);

counter : process(clk)
begin
    if rising_edge(clk) then
        cleanPrev <= clean;
        if clean = '1' and cleanPrev = '0' then
            presses <= presses + 1;
        elsif clean = '0' and cleanPrev = '1' then
            releases <= releases + 1;
        end if;
    end if;
end process;

stimulus : process
    procedure bounce(level : std_logic) is
    begin
        for i in 1 to 4 loop
            button <= level;
            wait for 17 ns;
            button <= not level;
            wait for 23 ns;
        end loop;
        button <= level;
    end procedure;
begin
    wait for 40 ns;
    bounce('1');
    wait for 200 ns;
    bounce('0');
    wait for 200 ns;
    
    if presses = 1 and releases = 1 then
        report "PASS: 8 bounces on press and 8 on release gave exactly 1 press and 1 release";
        report "ALL TESTS PASSED";
    else
        report "FAIL: " & integer'image(presses) & " presses, " & integer'image(releases) & " releases"
               severity error;
    end if;
    finished <= true;
    wait;
end process;

end Behavioral;
