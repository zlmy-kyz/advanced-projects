// LED、按键、拨码开关和系统信息
module gpio (
  input  logic        clk, rst,
  input  logic [31:0] clk_hz,                          // CPU 频率，软件用它换算时间
  input  logic        psel, penable, pwrite,
  input  logic [7:0]  paddr,
  input  logic [31:0] pwdata,
  output logic        pready,
  output logic [31:0] prdata,
  input  logic [3:0]  btn,
  input  logic [1:0]  sw,
  output logic [3:0]  led
);
  (* ASYNC_REG = "TRUE" *) logic [5:0] s0, s1;
  assign pready = 1'b1;
  always_ff @(posedge clk) begin
    s0 <= {sw, btn}; s1 <= s0;
    if (rst) led <= '0;
    else if (psel && penable && pwrite && paddr[7:2] == 6'd0) led <= pwdata[3:0];
  end
  always_comb case (paddr[7:2])
    6'd0:    prdata = {28'd0, led};
    6'd1:    prdata = {26'd0, s1};
    6'd2:    prdata = clk_hz;
    6'd3:    prdata = 32'h4150_0100 | rv_pkg::W;       // "AP"，版本 1，发射宽度
    default: prdata = '0;
  endcase
endmodule
