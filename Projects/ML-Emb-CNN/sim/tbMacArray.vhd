----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/20/2026 08:15:00 PM
-- Design Name: 
-- Module Name: tbMacArray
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

entity tbMacArray is
--  Port ( );
end tbMacArray;

architecture Behavioral of tbMacArray is

signal clk : std_logic := '0';
signal rst : std_logic := '1';
signal readIssued : std_logic := '0';
signal actReadData : signed(15 downto 0);
signal weightReadData : std_logic_vector(63 downto 0) := (others => '0');
signal codebook : LaneVector16;
signal load : std_logic := '0';
signal biases : LaneVector32;
signal acc : LaneVector32;
signal pipeBusy : std_logic;
signal finished : boolean := false;

signal tapIndex : integer range 0 to 3 := 0;
signal acc0 : signed(31 downto 0);
signal acc1 : signed(31 downto 0);
signal acc2 : signed(31 downto 0);
signal acc15 : signed(31 downto 0);

type ActArray is array (0 to 2) of integer;
type ReadPipeArray is array (0 to 3) of signed(15 downto 0);
signal readPipe : ReadPipeArray := (others => (others => '0'));
constant activations : ActArray := (2, 3, -1);

begin

clk <= not clk after 5 ns when not finished else '0';

MacArray1 : entity work.MacArray
port map(
    clk => clk,
    rst => rst,
    readIssued => readIssued,
    actReadData => actReadData,
    weightReadData => weightReadData,
    codebook => codebook,
    load => load,
    biases => biases,
    acc => acc,
    pipeBusy => pipeBusy
);

acc0 <= acc(0);
acc1 <= acc(1);
acc2 <= acc(2);
acc15 <= acc(15);

codebookFill : for lane in 0 to lanes-1 generate
    codebook(lane) <= to_signed(lane - 8, 16);
    biases(lane) <= to_signed(100 * lane, 32);
    weightReadData(4*lane+3 downto 4*lane) <= std_logic_vector(to_unsigned(lane, 4));
end generate;

memory : process(clk)
begin
    if rising_edge(clk) then
        if readIssued = '1' then
            readPipe(0) <= to_signed(activations(tapIndex), 16);
        else
            readPipe(0) <= (others => '0');
        end if;
        for i in 1 to 3 loop
            readPipe(i) <= readPipe(i-1);
        end loop;
    end if;
end process;

actReadData <= readPipe(3);

stimulus : process
    variable errors : integer := 0;
    variable expected : integer;
begin
    wait for 20 ns;
    rst <= '0';
    wait until rising_edge(clk);
    load <= '1';
    wait until rising_edge(clk);
    load <= '0';
    for k in 0 to 2 loop
        tapIndex <= k;
        readIssued <= '1';
        wait until rising_edge(clk);
    end loop;
    readIssued <= '0';
    wait until rising_edge(clk) and pipeBusy = '0';
    wait until rising_edge(clk);
    
    for lane in 0 to lanes-1 loop
        expected := 100 * lane + (2 + 3 - 1) * (lane - 8);
        if to_integer(acc(lane)) /= expected then
            errors := errors + 1;
            report "FAIL lane " & integer'image(lane) & " = " & integer'image(to_integer(acc(lane)))
                   & ", expected " & integer'image(expected) severity error;
        end if;
    end loop;
    report "lane 0 = " & integer'image(to_integer(acc(0))) & " (bias 0 + 4 x -8)";
    report "lane 15 = " & integer'image(to_integer(acc(15))) & " (bias 1500 + 4 x 7)";
    
    if errors = 0 then
        report "ALL TESTS PASSED: all 16 lanes = bias + (2 + 3 - 1) x weight";
    else
        report integer'image(errors) & " LANE(S) WRONG" severity error;
    end if;
    wait for 20 ns;
    finished <= true;
    wait;
end process;

end Behavioral;
