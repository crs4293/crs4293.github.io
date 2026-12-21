----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/17/2026 05:38:28 PM
-- Design Name: 
-- Module Name: Ram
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

entity Ram is
--  Port ( );
    generic(
        dataWidth : integer := 16;
        addrWidth : integer := 13;
        depth : integer := 5408
    );
    Port(
        
        clk : in std_logic;
        
        we : in std_logic;
        writeAddr : in unsigned(addrWidth-1 downto 0);
        dataIn : in std_logic_vector(dataWidth-1 downto 0);
        
        readAddr : in unsigned(addrWidth-1 downto 0);
        dataOut : out std_logic_vector(dataWidth-1 downto 0)
        
    );
end Ram;

architecture Behavioral of Ram is

type ramType is array (0 to depth-1) of std_logic_vector(dataWidth-1 downto 0);
signal mem : ramType := (others => (others => '0'));

attribute ram_style : string;
attribute ram_style of mem : signal is "block";

begin

process(clk)
begin
    if rising_edge(clk) then
        
        if we = '1' and to_integer(writeAddr) < depth then
            mem(to_integer(writeAddr)) <= dataIn;
        end if;
        
        if to_integer(readAddr) < depth then
            dataOut <= mem(to_integer(readAddr));
        else
            dataOut <= (others => '0');
        end if;
    end if;
end process;

end Behavioral;
