// 进位保留加法器树：N 个 WD 位的数压缩成 2 个（和不变，模 2^WD），每层 3 行变 2 行
module csa_tree #(parameter int N = 18, parameter int WD = 64) (input logic [N-1:0][WD-1:0] d, output logic [WD-1:0] s, c);
  if (N == 2) begin : g_end
    assign s = d[0]; assign c = d[1];
  end else begin : g_lv
    localparam int G = N / 3, R = N % 3, M = 2 * G + R;
    logic [M-1:0][WD-1:0] q;
    for (genvar i = 0; i < G; i++) begin : g_fa
      logic [WD-1:0] a, b, e, maj;
      assign a = d[3*i]; assign b = d[3*i+1]; assign e = d[3*i+2];
      assign maj = (a & b) | (e & (a | b));
      assign q[2*i]   = a ^ b ^ e;
      assign q[2*i+1] = {maj[WD-2:0], 1'b0};
    end
    for (genvar i = 0; i < R; i++) begin : g_r assign q[2*G+i] = d[3*G+i]; end
    csa_tree #(.N(M), .WD(WD)) u (.d(q), .s, .c);
  end
endmodule
