----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/17/2026 05:38:08 PM
-- Design Name: 
-- Module Name: debounce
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

entity debounce is
--  Port ( );
    generic(
        stableCycles : integer := 2000000
    );
    Port(
        
        clk : in std_logic;
        btnSignal : in std_logic;
        
        cleanOut : out std_logic
        
    );
end debounce;

architecture Behavioral of debounce is

signal sync0 : std_logic := '0';
signal sync1 : std_logic := '0';
signal level : std_logic := '0';
signal counter : integer range 0 to stableCycles := 0;

begin

process(clk)
begin
    if rising_edge(clk) then
        sync0 <= btnSignal;
        sync1 <= sync0;
        
        if sync1 = level then
            counter <= 0;
        elsif counter = stableCycles then
            level <= sync1;
            counter <= 0;
        else
            counter <= counter + 1;
        end if;
    end if;
end process;

cleanOut <= level;

end Behavioral;
