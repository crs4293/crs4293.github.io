----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/17/2026 05:38:09 PM
-- Design Name: 
-- Module Name: tbCnn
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

use STD.TEXTIO.ALL;

entity tbCnn is
--  Port ( );
    generic(
        weightsFile : string := "../../../../../python/out/hwWrites.txt";
        imageFile : string := "../../../../../python/out/vectors/img0Writes.txt";
        goldenFile : string := "../../../../../python/out/vectors/img0L4Fc.txt";
        numOut : integer := 10
    );
end tbCnn;

architecture Behavioral of tbCnn is

signal clk : std_logic := '0';
signal resetn : std_logic := '0';
signal awAddr : std_logic_vector(15 downto 0) := (others => '0');
signal arAddr : std_logic_vector(15 downto 0) := (others => '0');
signal awValid : std_logic := '0';
signal wValid : std_logic := '0';
signal bReady : std_logic := '0';
signal arValid : std_logic := '0';
signal rReady : std_logic := '0';
signal awReady : std_logic;
signal wReady : std_logic;
signal bValid : std_logic;
signal arReady : std_logic;
signal rValid : std_logic;
signal wData : std_logic_vector(31 downto 0);
signal rData : std_logic_vector(31 downto 0);
signal bResp : std_logic_vector(1 downto 0);
signal rResp : std_logic_vector(1 downto 0);
signal led : std_logic_vector(3 downto 0);
signal btn : std_logic := '0';
signal btnClean : std_logic;
signal finished : boolean := false;

begin

clk <= not clk after 5 ns when not finished else '0';

Debounce1 : entity work.debounce
generic map(
    stableCycles => 10
)
port map(
    clk => clk,
    btnSignal => btn,
    cleanOut => btnClean
);

Cnn1 : entity work.cnn
port map(
    s_axi_aclk => clk,
    s_axi_aresetn => resetn,
    s_axi_awaddr => awAddr,
    s_axi_awprot => "000",
    s_axi_awvalid => awValid,
    s_axi_awready => awReady,
    s_axi_wdata => wData,
    s_axi_wstrb => "1111",
    s_axi_wvalid => wValid,
    s_axi_wready => wReady,
    s_axi_bresp => bResp,
    s_axi_bvalid => bValid,
    s_axi_bready => bReady,
    s_axi_araddr => arAddr,
    s_axi_arprot => "000",
    s_axi_arvalid => arValid,
    s_axi_arready => arReady,
    s_axi_rdata => rData,
    s_axi_rresp => rResp,
    s_axi_rvalid => rValid,
    s_axi_rready => rReady,
    btn => btnClean,
    led => led
);

stimulus : process
    file f : text;
    variable fileLine : line;
    variable offset : integer;
    variable value : integer;
    variable readValue : std_logic_vector(31 downto 0);
    variable errors : integer := 0;
    variable expected : integer;
    variable startTime : time;
    
    procedure axiWrite(addr : integer; data : std_logic_vector(31 downto 0)) is
    begin
        awAddr <= std_logic_vector(to_unsigned(addr, 16));
        wData <= data;
        awValid <= '1';
        wValid <= '1';
        bReady <= '1';
        wait until rising_edge(clk) and awReady = '1';
        awValid <= '0';
        wValid <= '0';
        if bValid = '0' then
            wait until rising_edge(clk) and bValid = '1';
        end if;
        wait until rising_edge(clk);
        bReady <= '0';
    end procedure;
    
    procedure axiRead(addr : integer; data : out std_logic_vector(31 downto 0)) is
    begin
        arAddr <= std_logic_vector(to_unsigned(addr, 16));
        arValid <= '1';
        rReady <= '1';
        wait until rising_edge(clk) and arReady = '1';
        arValid <= '0';
        if rValid = '0' then
            wait until rising_edge(clk) and rValid = '1';
        end if;
        data := rData;
        wait until rising_edge(clk);
        rReady <= '0';
    end procedure;
    
    procedure replay(name : string) is
    begin
        file_open(f, name, read_mode);
        while not endfile(f) loop
            readline(f, fileLine);
            read(fileLine, offset);
            read(fileLine, value);
            axiWrite(offset, std_logic_vector(to_signed(value, 32)));
        end loop;
        file_close(f);
    end procedure;
    
begin
    wait for 50 ns;
    resetn <= '1';
    wait until rising_edge(clk);
    
    axiRead(16#18#, readValue);
    assert readValue = x"434E4E31" report "ID register wrong" severity failure;
    
    replay(weightsFile);
    report "weights loaded";
    replay(imageFile);
    report "image loaded";
    
    startTime := now;
    axiWrite(16#00#, x"00000001");
    loop
        axiRead(16#04#, readValue);
        exit when readValue(1) = '1';
    end loop;
    report "inference took " & integer'image((now - startTime) / 10 ns) & " clock cycles";
    
    file_open(f, goldenFile, read_mode);
    for i in 0 to numOut - 1 loop
        readline(f, fileLine);
        read(fileLine, expected);
        axiRead(16#40# + 4 * i, readValue);
        if to_integer(signed(readValue)) /= expected then
            errors := errors + 1;
            report "logit " & integer'image(i) & " = " & integer'image(to_integer(signed(readValue)))
                   & ", expected " & integer'image(expected) severity error;
        end if;
    end loop;
    file_close(f);
    
    axiRead(16#04#, readValue);
    report "predicted digit " & integer'image(to_integer(unsigned(readValue(7 downto 4))))
           & ", LEDs = " & integer'image(to_integer(unsigned(led)));
    
    if errors = 0 then
        report "PASS: all logits match the Python golden model";
    else
        report "FAIL: " & integer'image(errors) & " logits differ" severity error;
    end if;
    
    finished <= true;
    wait;
end process;

end Behavioral;
