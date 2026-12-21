----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/17/2026 05:38:08 PM
-- Design Name: 
-- Module Name: CnnPkg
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

package CnnPkg is

    constant lanes : integer := 16;
    constant maxLayers : integer := 8;
    constant actDepth : integer := 21632;
    constant actAddrWidth : integer := 15;
    constant weightDepth : integer := 8192;
    constant weightAddrWidth : integer := 13;
    constant biasDepth : integer := 2048;
    constant biasAddrWidth : integer := 11;
    constant numLogits : integer := 16;
    
    constant typeConv : integer := 1;
    constant typePool : integer := 2;
    constant typeFc : integer := 3;
    
    constant fieldType : integer := 0;
    constant fieldInHeight : integer := 1;
    constant fieldInWidth : integer := 2;
    constant fieldInChannels : integer := 3;
    constant fieldOutChannels : integer := 4;
    constant fieldShift : integer := 5;
    constant fieldFlags : integer := 6;
    constant fieldWeightBase : integer := 7;
    constant fieldBiasBase : integer := 8;
    constant numFields : integer := 9;
    
    type DescArray is array (0 to maxLayers*16-1) of unsigned(31 downto 0);
    type CodebookArray is array (0 to maxLayers*16-1) of signed(15 downto 0);
    type LaneVector16 is array (0 to lanes-1) of signed(15 downto 0);
    type LaneVector32 is array (0 to lanes-1) of signed(31 downto 0);
    type LogitArray is array (0 to numLogits-1) of signed(31 downto 0);
    
    constant netLayers : integer := 5;
    type LayerTable is array (0 to netLayers-1) of integer;
    constant netType : LayerTable := (typeConv, typePool, typeConv, typePool, typeFc);
    constant netInWidth : LayerTable := (28, 26, 13, 11, 5);
    constant netInChannels : LayerTable := (1, 8, 8, 16, 16);
    constant netOutChannels : LayerTable := (8, 8, 16, 16, 10);
    constant netInSize : LayerTable := (784, 676, 169, 121, 25);
    constant netOutHeight : LayerTable := (26, 13, 11, 5, 1);
    constant netOutWidth : LayerTable := (26, 13, 11, 5, 1);
    constant netOutSize : LayerTable := (676, 169, 121, 25, 1);
    constant netTaps : LayerTable := (9, 0, 72, 0, 400);

end package CnnPkg;
