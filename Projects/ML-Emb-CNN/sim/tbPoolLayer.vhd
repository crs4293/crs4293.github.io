----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/20/2026 08:15:00 PM
-- Design Name: 
-- Module Name: tbPoolLayer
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

entity tbPoolLayer is
--  Port ( );
end tbPoolLayer;

architecture Behavioral of tbPoolLayer is

signal clk : std_logic := '0';
signal rst : std_logic := '1';
signal start : std_logic := '0';
signal actReadAddr : unsigned(15 downto 0);
signal actReadData : signed(15 downto 0);
signal actWe : std_logic;
signal actWriteAddr : unsigned(15 downto 0);
signal actWriteData : signed(15 downto 0);
signal done : std_logic;
signal finished : boolean := false;

type IntArray is array (natural range <>) of integer;
constant inputMap : IntArray(0 to 31) := (
     1,  5,  2,  0,
     3,  4,  8,  6,
    -1, -7,  9,  9,
    -3, -2,  4, 12,
    
    10, 20, 30, 40,
    50, 60, 70, 80,
    -5, -6, -7, -8,
    -9, -4, -3, -2
);
constant expectedMap : IntArray(0 to 7) := (5, 8, -1, 12, 60, 80, -4, -2);
signal outputMap : IntArray(0 to 7) := (others => 0);

type ReadPipeArray is array (0 to 3) of signed(15 downto 0);
signal readPipe : ReadPipeArray := (others => (others => '0'));

begin

clk <= not clk after 5 ns when not finished else '0';

PoolLayer1 : entity work.PoolLayer
port map(
    clk => clk,
    rst => rst,
    start => start,
    inWidth => to_unsigned(4, 16),
    inSize => to_unsigned(16, 16),
    inChannels => to_unsigned(2, 16),
    outHeight => to_unsigned(2, 16),
    outWidth => to_unsigned(2, 16),
    actReadAddr => actReadAddr,
    actReadData => actReadData,
    actWe => actWe,
    actWriteAddr => actWriteAddr,
    actWriteData => actWriteData,
    done => done
);

actReadData <= readPipe(3);

memory : process(clk)
begin
    if rising_edge(clk) then
        if to_integer(actReadAddr) < 32 then
            readPipe(0) <= to_signed(inputMap(to_integer(actReadAddr)), 16);
        else
            readPipe(0) <= (others => '0');
        end if;
        for i in 1 to 3 loop
            readPipe(i) <= readPipe(i-1);
        end loop;
        if actWe = '1' then
            outputMap(to_integer(actWriteAddr)) <= to_integer(actWriteData);
        end if;
    end if;
end process;

stimulus : process
    variable errors : integer := 0;
begin
    wait for 20 ns;
    rst <= '0';
    wait until rising_edge(clk);
    start <= '1';
    wait until rising_edge(clk);
    start <= '0';
    wait until rising_edge(clk) and done = '1';
    wait until rising_edge(clk);
    wait until rising_edge(clk);
    
    for i in 0 to 7 loop
        if outputMap(i) = expectedMap(i) then
            report "PASS output " & integer'image(i) & " = " & integer'image(outputMap(i));
        else
            errors := errors + 1;
            report "FAIL output " & integer'image(i) & " = " & integer'image(outputMap(i))
                   & ", expected " & integer'image(expectedMap(i)) severity error;
        end if;
    end loop;
    
    if errors = 0 then
        report "ALL TESTS PASSED: 2 channels of 4x4 pooled to 2x2";
    else
        report integer'image(errors) & " OUTPUT(S) WRONG" severity error;
    end if;
    wait for 20 ns;
    finished <= true;
    wait;
end process;

end Behavioral;
