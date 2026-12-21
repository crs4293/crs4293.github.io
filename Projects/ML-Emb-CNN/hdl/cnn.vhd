----------------------------------------------------------------------------------
-- Company: 
-- Engineer: 
-- 
-- Create Date: 12/17/2026 05:38:08 PM
-- Design Name: 
-- Module Name: cnn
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

entity cnn is
--  Port ( );
    Port(
        
        s_axi_aclk : in std_logic;
        s_axi_aresetn : in std_logic;
        s_axi_awaddr : in std_logic_vector(15 downto 0);
        s_axi_awprot : in std_logic_vector(2 downto 0);
        s_axi_awvalid : in std_logic;
        s_axi_awready : out std_logic;
        s_axi_wdata : in std_logic_vector(31 downto 0);
        s_axi_wstrb : in std_logic_vector(3 downto 0);
        s_axi_wvalid : in std_logic;
        s_axi_wready : out std_logic;
        s_axi_bresp : out std_logic_vector(1 downto 0);
        s_axi_bvalid : out std_logic;
        s_axi_bready : in std_logic;
        s_axi_araddr : in std_logic_vector(15 downto 0);
        s_axi_arprot : in std_logic_vector(2 downto 0);
        s_axi_arvalid : in std_logic;
        s_axi_arready : out std_logic;
        s_axi_rdata : out std_logic_vector(31 downto 0);
        s_axi_rresp : out std_logic_vector(1 downto 0);
        s_axi_rvalid : out std_logic;
        s_axi_rready : in std_logic;
        
        btn : in std_logic;
        led : out std_logic_vector(3 downto 0)
        
    );
end cnn;

architecture Behavioral of cnn is

signal clk : std_logic;
signal rst : std_logic;

signal awReadyReg : std_logic := '0';
signal wReadyReg : std_logic := '0';
signal bValidReg : std_logic := '0';
signal arReadyReg : std_logic := '0';
signal rValidReg : std_logic := '0';
signal rDataReg : std_logic_vector(31 downto 0) := (others => '0');

signal startPulse : std_logic := '0';
signal memSelect : unsigned(3 downto 0) := (others => '0');
signal memAddr : unsigned(19 downto 0) := (others => '0');
signal numLayers : unsigned(3 downto 0) := (others => '0');
signal ledCtrl : std_logic_vector(4 downto 0) := (others => '0');
signal weightLow : std_logic_vector(31 downto 0) := (others => '0');
signal desc : DescArray := (others => (others => '0'));
signal codebook : CodebookArray := (others => (others => '0'));

signal writeValid : std_logic := '0';
signal writeOffset : integer range 0 to 63 := 0;
signal writeData : std_logic_vector(31 downto 0) := (others => '0');
signal readPending : std_logic := '0';
signal tableData : std_logic_vector(31 downto 0) := (others => '0');
signal tableIndex : integer range 0 to 127 := 0;
signal codebookWe : std_logic := '0';
signal descWe : std_logic := '0';
signal readOffset : integer range 0 to 63 := 0;

signal hostAWe : std_logic := '0';
signal hostWeightWe : std_logic := '0';
signal hostBiasWe : std_logic := '0';
signal hostAddr : unsigned(19 downto 0) := (others => '0');
signal hostData : std_logic_vector(31 downto 0) := (others => '0');
signal hostWeightWord : std_logic_vector(63 downto 0) := (others => '0');

signal engAReadAddr : unsigned(actAddrWidth-1 downto 0);
signal engAWriteAddr : unsigned(actAddrWidth-1 downto 0);
signal engBReadAddr : unsigned(actAddrWidth-1 downto 0);
signal engBWriteAddr : unsigned(actAddrWidth-1 downto 0);
signal engAWe : std_logic;
signal engBWe : std_logic;
signal engAWriteData : std_logic_vector(15 downto 0);
signal engBWriteData : std_logic_vector(15 downto 0);
signal aReadData : std_logic_vector(15 downto 0);
signal bReadData : std_logic_vector(15 downto 0);
signal engWeightReadAddr : unsigned(weightAddrWidth-1 downto 0);
signal weightReadData : std_logic_vector(63 downto 0);
signal engBiasReadAddr : unsigned(biasAddrWidth-1 downto 0);
signal biasReadData : std_logic_vector(31 downto 0);
signal busy : std_logic;
signal done : std_logic;
signal logits : LogitArray;
signal pred : unsigned(3 downto 0);

signal aWe : std_logic := '0';
signal aWriteAddr : unsigned(actAddrWidth-1 downto 0) := (others => '0');
signal aWriteData : std_logic_vector(15 downto 0) := (others => '0');

signal btnCount : unsigned(15 downto 0) := (others => '0');
signal btnPrev : std_logic := '0';

begin

clk <= s_axi_aclk;
rst <= not s_axi_aresetn;

s_axi_awready <= awReadyReg;
s_axi_wready <= wReadyReg;
s_axi_bresp <= "00";
s_axi_bvalid <= bValidReg;
s_axi_arready <= arReadyReg;
s_axi_rdata <= rDataReg;
s_axi_rresp <= "00";
s_axi_rvalid <= rValidReg;

process(clk)
    variable regOffset : integer;
begin
    if rising_edge(clk) then
        startPulse <= '0';
        hostAWe <= '0';
        hostWeightWe <= '0';
        hostBiasWe <= '0';
        awReadyReg <= '0';
        wReadyReg <= '0';
        arReadyReg <= '0';
        writeValid <= '0';
        codebookWe <= '0';
        descWe <= '0';
        
        if rst = '1' then
            bValidReg <= '0';
            rValidReg <= '0';
            readPending <= '0';
            numLayers <= (others => '0');
            ledCtrl <= (others => '0');
        else
            if s_axi_awvalid = '1' and s_axi_wvalid = '1' and bValidReg = '0' and awReadyReg = '0' then
                awReadyReg <= '1';
                wReadyReg <= '1';
                bValidReg <= '1';
                writeValid <= '1';
                writeOffset <= to_integer(unsigned(s_axi_awaddr(7 downto 2)));
                writeData <= s_axi_wdata;
            end if;
            
            if writeValid = '1' then
                case writeOffset is
                    when 0 =>
                        startPulse <= writeData(0);
                    when 2 =>
                        memSelect <= unsigned(writeData(27 downto 24));
                        memAddr <= unsigned(writeData(19 downto 0));
                    when 3 =>
                        hostAddr <= memAddr;
                        hostData <= writeData;
                        tableIndex <= to_integer(memAddr(6 downto 0));
                        tableData <= writeData;
                        memAddr <= memAddr + 1;
                        case to_integer(memSelect) is
                            when 0 =>
                                hostAWe <= '1';
                            when 1 =>
                                if memAddr(0) = '0' then
                                    weightLow <= writeData;
                                else
                                    hostWeightWord <= writeData & weightLow;
                                    hostWeightWe <= '1';
                                end if;
                            when 2 =>
                                codebookWe <= '1';
                            when 3 =>
                                hostBiasWe <= '1';
                            when 4 =>
                                descWe <= '1';
                            when others =>
                                null;
                        end case;
                    when 4 =>
                        numLayers <= unsigned(writeData(3 downto 0));
                    when 5 =>
                        ledCtrl <= writeData(4 downto 0);
                    when others =>
                        null;
                end case;
            end if;
            
            if bValidReg = '1' and s_axi_bready = '1' then
                bValidReg <= '0';
            end if;
            
            if s_axi_arvalid = '1' and rValidReg = '0' and arReadyReg = '0' and readPending = '0' then
                arReadyReg <= '1';
                readPending <= '1';
                readOffset <= to_integer(unsigned(s_axi_araddr(7 downto 2)));
            end if;
            
            if readPending = '1' then
                readPending <= '0';
                rValidReg <= '1';
                regOffset := readOffset;
                rDataReg <= (others => '0');
                
                case regOffset is
                    when 1 =>
                        rDataReg(0) <= busy;
                        rDataReg(1) <= done;
                        rDataReg(7 downto 4) <= std_logic_vector(pred);
                        rDataReg(8) <= btn;
                        rDataReg(31 downto 16) <= std_logic_vector(btnCount);
                    when 2 =>
                        rDataReg(27 downto 24) <= std_logic_vector(memSelect);
                        rDataReg(19 downto 0) <= std_logic_vector(memAddr);
                    when 4 =>
                        rDataReg(3 downto 0) <= std_logic_vector(numLayers);
                    when 5 =>
                        rDataReg(4 downto 0) <= ledCtrl;
                    when 6 =>
                        rDataReg <= x"434E4E31";
                    when 16 to 31 =>
                        rDataReg <= std_logic_vector(logits(regOffset - 16));
                    when others =>
                        null;
                end case;
            end if;
            
            if rValidReg = '1' and s_axi_rready = '1' then
                rValidReg <= '0';
            end if;
        end if;
    end if;
end process;

process(clk)
begin
    if rising_edge(clk) then
        if codebookWe = '1' then
            codebook(tableIndex) <= signed(tableData(15 downto 0));
        end if;
        if descWe = '1' then
            desc(tableIndex) <= unsigned(tableData);
        end if;
    end if;
end process;

process(clk)
begin
    if rising_edge(clk) then
        if busy = '1' then
            aWe <= engAWe;
            aWriteAddr <= engAWriteAddr;
            aWriteData <= engAWriteData;
        else
            aWe <= hostAWe;
            aWriteAddr <= hostAddr(actAddrWidth-1 downto 0);
            aWriteData <= hostData(15 downto 0);
        end if;
    end if;
end process;

RamA : entity work.Ram
generic map(
    dataWidth => 16,
    addrWidth => actAddrWidth,
    depth => actDepth
)
port map(
    clk => clk,
    we => aWe,
    writeAddr => aWriteAddr,
    dataIn => aWriteData,
    readAddr => engAReadAddr,
    dataOut => aReadData
);

RamB : entity work.Ram
generic map(
    dataWidth => 16,
    addrWidth => actAddrWidth,
    depth => actDepth
)
port map(
    clk => clk,
    we => engBWe,
    writeAddr => engBWriteAddr,
    dataIn => engBWriteData,
    readAddr => engBReadAddr,
    dataOut => bReadData
);

RamWeights : entity work.Ram
generic map(
    dataWidth => 64,
    addrWidth => weightAddrWidth,
    depth => weightDepth
)
port map(
    clk => clk,
    we => hostWeightWe,
    writeAddr => hostAddr(weightAddrWidth downto 1),
    dataIn => hostWeightWord,
    readAddr => engWeightReadAddr,
    dataOut => weightReadData
);

RamBias : entity work.Ram
generic map(
    dataWidth => 32,
    addrWidth => biasAddrWidth,
    depth => biasDepth
)
port map(
    clk => clk,
    we => hostBiasWe,
    writeAddr => hostAddr(biasAddrWidth-1 downto 0),
    dataIn => hostData,
    readAddr => engBiasReadAddr,
    dataOut => biasReadData
);

CnnEngine1 : entity work.cnnEngine
port map(
    clk => clk,
    rst => rst,
    start => startPulse,
    desc => desc,
    codebook => codebook,
    aReadAddr => engAReadAddr,
    aReadData => aReadData,
    aWe => engAWe,
    aWriteAddr => engAWriteAddr,
    aWriteData => engAWriteData,
    bReadAddr => engBReadAddr,
    bReadData => bReadData,
    bWe => engBWe,
    bWriteAddr => engBWriteAddr,
    bWriteData => engBWriteData,
    weightReadAddr => engWeightReadAddr,
    weightReadData => weightReadData,
    biasReadAddr => engBiasReadAddr,
    biasReadData => biasReadData,
    busy => busy,
    done => done,
    logits => logits,
    pred => pred
);

process(clk)
begin
    if rising_edge(clk) then
        btnPrev <= btn;
        if btn = '1' and btnPrev = '0' then
            btnCount <= btnCount + 1;
        end if;
    end if;
end process;

led <= ledCtrl(3 downto 0) when ledCtrl(4) = '1' else std_logic_vector(pred);

end Behavioral;
