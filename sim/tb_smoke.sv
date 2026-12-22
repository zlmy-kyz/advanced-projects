// 冒烟测试，给 Vivado 自带的仿真器用：上电 → 收到下载程序的 "BOOT " → 发 'P' → 应该回 'K'
`timescale 1ns/1ps
module tb_smoke;
  localparam int BAUD = 5_000_000;             // 仿真里用快一点的波特率
`ifdef VERILATOR
  localparam real TBIT = 160;                  // 替身 MMCM 不变频，CPU 实际跑在 125MHz，每个 bit 20 拍
`else
  localparam real TBIT = 1.0e9 / BAUD;
`endif
  logic clk = 0, rx = 1, tx;
  logic [3:0] btn = 4'b0001, led;
  always #4 clk = ~clk;
  fpga_top #(.CLK_DIV8(80), .BAUD(BAUD)) dut (.clk125(clk), .btn(btn), .sw(2'b00), .led(led), .uart_tx(tx), .uart_rx(rx));
  byte unsigned got [$];
  byte unsigned b;
  initial begin #600; forever begin           // 复位以后才开始听
    @(negedge tx); #(TBIT * 1.5);
    for (int i = 0; i < 8; i++) begin b[i] = tx; #(TBIT); end
    got.push_back(b);
  end end
  task send(input byte unsigned c);
    rx = 0; #(TBIT);
    for (int i = 0; i < 8; i++) begin rx = c[i]; #(TBIT); end
    rx = 1; #(TBIT);
  endtask
  initial begin
    #500 btn = 0;
    fork
      wait (got.size() >= 11);                  // "\r\nBOOT " + 4 字节 ID
      begin #400_000; $display("FAIL：400us 内没有收到启动信息，只有 %0d 个字节", got.size()); $finish; end
    join_any
    disable fork;
    if (got[2] != "B" || got[3] != "O" || got[4] != "O" || got[5] != "T") begin $display("FAIL：启动信息不对"); $finish; end
    #2000 send("P");
    #20000;
    if (got.size() == 12 && got[11] == "K") $display("PASS：下载程序启动并应答"); else $display("FAIL：没有应答，共收到 %0d 个字节", got.size());
    $finish;
  end
endmodule
