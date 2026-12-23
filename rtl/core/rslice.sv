// valid / ready 通道上的寄存器片：两个方向的信号都直接从寄存器出来，切断组合路径。延迟 1 拍，仍然每拍能过一个
module rslice #(parameter int N = 1) (
  input  logic         clk, rst,
  input  logic         iv,
  output logic         ir,
  input  logic [N-1:0] id,
  output logic         ov,
  input  logic         ore,
  output logic [N-1:0] od,
  output logic         ov_n,                   // 下一拍的 ov、od，给要提前一拍准备的一方
  output logic [N-1:0] od_n
);
  logic         v1;                            // 出口堵住的那一拍多收进来的一个
  logic [N-1:0] d1;
  assign ir   = !v1;
  assign ov_n = !rst && ((!ov || ore) ? v1 || iv : 1'b1);
  assign od_n = !(!ov || ore) ? od : v1 ? d1 : id;
  always_ff @(posedge clk) begin
    ov <= ov_n; od <= od_n;
    if (rst || !ov || ore) v1 <= 1'b0;
    else if (iv) v1 <= 1'b1;                   // 已经有一个时 ir = 0，对方不会再给，保持就行
    if (ir) d1 <= id;
  end
endmodule
