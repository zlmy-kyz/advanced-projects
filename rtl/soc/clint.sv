// 定时器和软件中断，地址布局和 SiFive CLINT 一样（Linux 能直接用）
module clint #(parameter int TICK = 10) (          // 每 TICK 个时钟 mtime 加 1
  input  logic        clk, rst,
  input  logic        psel, penable, pwrite,
  input  logic [15:0] paddr,
  input  logic [31:0] pwdata,
  output logic        pready,
  output logic [31:0] prdata,
  output logic        msip, mtip,
  output logic [63:0] mtime
);
  logic [63:0] cmp;
  logic [7:0]  pre;
  logic        wr;
  assign pready = 1'b1;
  assign wr = psel && penable && pwrite;
  always_ff @(posedge clk) begin
    if (rst) begin msip <= 1'b0; mtime <= '0; cmp <= '1; pre <= '0; mtip <= 1'b0; end
    else begin
      pre <= pre == 8'(TICK-1) ? '0 : pre + 8'd1;
      if (pre == 8'(TICK-1)) mtime <= mtime + 64'd1;
      mtip <= mtime >= cmp;
      if (wr) case (paddr)
        16'h0000: msip <= pwdata[0];
        16'h4000: begin cmp[31:0]  <= pwdata; mtip <= 1'b0; end
        16'h4004: begin cmp[63:32] <= pwdata; mtip <= 1'b0; end
        16'hBFF8: mtime[31:0]  <= pwdata;
        16'hBFFC: mtime[63:32] <= pwdata;
        default: ;
      endcase
    end
  end
  always_comb case (paddr)
    16'h0000: prdata = {31'd0, msip};
    16'h4000: prdata = cmp[31:0];
    16'h4004: prdata = cmp[63:32];
    16'hBFF8: prdata = mtime[31:0];
    16'hBFFC: prdata = mtime[63:32];
    default:  prdata = '0;
  endcase
endmodule
