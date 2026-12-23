// 网表功能仿真的测试台，由 fpga/netsim.tcl 调用。串口每位 16 个 CPU 时钟；收到的字符写进 out.txt，收满自写 C 测试的 11 行就停
`timescale 1ps/1ps
module tb_net;
  logic       clk = 0, tx;
  logic [3:0] btn = 4'b0001, led;
  logic [7:0] b;
  int         f, n = 0, nl = 0, k;
  always #4000 clk = ~clk;
  fpga_top dut (.clk125(clk), .btn(btn), .sw(2'b00), .led(led), .uart_tx(tx), .uart_rx(1'b1));
  initial begin f = $fopen("out.txt", "wb"); #1500000 btn = 0; end
  // 一位的长度按 CPU 时钟数：不用知道频率
  initial begin
    wait (btn == 0); repeat (20) @(posedge dut.clk);
    forever begin
      @(negedge tx); repeat (24) @(posedge dut.clk);
      for (int i = 0; i < 8; i++) begin b[i] = tx; repeat (16) @(posedge dut.clk); end
      $fwrite(f, "%c", b); n++;
      if (b == 8'h0A) begin nl++; $fflush(f); if (nl == 11) begin $display("收完 %0d 行 %0d 个字符", nl, n); $fclose(f); $finish; end end
    end
  end
  initial begin repeat (800000) @(posedge clk); $display("超时，只收到 %0d 行 %0d 个字符", nl, n); $fclose(f); $finish; end
endmodule
