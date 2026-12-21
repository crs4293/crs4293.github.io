----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/19/2026 05:40:00 PM
-- Design Name: 
-- Module Name: MacArray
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

entity MacArray is
--  Port ( );
    Port(
        
        clk : in std_logic;
        rst : in std_logic;
        
        readIssued : in std_logic;
        actReadData : in signed(15 downto 0);
        weightReadData : in std_logic_vector(63 downto 0);
        codebook : in LaneVector16;
        
        load : in std_logic;
        biases : in LaneVector32;
        
        acc : out LaneVector32;
        pipeBusy : out std_logic
        
    );
end MacArray;

architecture Behavioral of MacArray is

signal addrValid : std_logic := '0';
signal readValid : std_logic := '0';
signal bufferValid : std_logic := '0';
signal dataValid : std_logic := '0';
signal operandValid : std_logic := '0';
signal multiplyValid : std_logic := '0';
signal productValid : std_logic := '0';
signal actReg : signed(15 downto 0) := (others => '0');
signal weightReg : LaneVector16 := (others => (others => '0'));
signal multiplyReg : LaneVector32 := (others => (others => '0'));
signal products : LaneVector32 := (others => (others => '0'));
signal accReg : LaneVector32 := (others => (others => '0'));
signal loadReg : std_logic := '0';
signal pipeBusyReg : std_logic := '0';
signal biasesReg : LaneVector32 := (others => (others => '0'));

begin

acc <= accReg;
pipeBusy <= pipeBusyReg;

process(clk)
    variable nibble : integer;
begin
    if rising_edge(clk) then
        if rst = '1' then
            addrValid <= '0';
            readValid <= '0';
            bufferValid <= '0';
            loadReg <= '0';
            pipeBusyReg <= '0';
            dataValid <= '0';
            operandValid <= '0';
            multiplyValid <= '0';
            productValid <= '0';
        else
            addrValid <= readIssued;
            readValid <= addrValid;
            bufferValid <= readValid;
            dataValid <= bufferValid;
            loadReg <= load;
            pipeBusyReg <= readIssued or addrValid or readValid or bufferValid or dataValid or operandValid or multiplyValid;
            biasesReg <= biases;
            operandValid <= dataValid;
            multiplyValid <= operandValid;
            productValid <= multiplyValid;

            if dataValid = '1' then
                actReg <= actReadData;
                for lane in 0 to lanes-1 loop
                    nibble := to_integer(unsigned(weightReadData(4*lane+3 downto 4*lane)));
                    weightReg(lane) <= codebook(nibble);
                end loop;
            end if;

            if operandValid = '1' then
                for lane in 0 to lanes-1 loop
                    multiplyReg(lane) <= actReg * weightReg(lane);
                end loop;
            end if;

            if multiplyValid = '1' then
                products <= multiplyReg;
            end if;

            if productValid = '1' then
                for lane in 0 to lanes-1 loop
                    accReg(lane) <= accReg(lane) + products(lane);
                end loop;
            end if;
            
            if loadReg = '1' then
                accReg <= biasesReg;
            end if;
        end if;
    end if;
end process;

end Behavioral;
