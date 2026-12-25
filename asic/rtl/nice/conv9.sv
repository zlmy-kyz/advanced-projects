// 3x3 窗口乘系数再求和：9 个（4 位有符号系数 × 8 位无符号像素）。
// 系数是编好的基 4 Booth 码（每个系数两位码，各 {取负, 2 倍, 1 倍}），每个乘积 2 个部分积，一共 18 行，和 9 个"取反加一"的 1 一起压缩，最后只做一次 16 位加法。
module conv9 (input logic [8:0][1:0][2:0] e, input logic [8:0][7:0] p, output logic [15:0] y);
  logic [27:0][15:0] row;
  logic [15:0]       s, c;
  always_comb begin
    logic [15:0] kc;
    row = '0; kc = '0;
    for (int n = 0; n < 9; n++) begin
      for (int i = 0; i < 2; i++) begin
        logic [9:0] q;
        q   = (({10{e[n][i][0]}} & {2'b00, p[n]}) | ({10{e[n][i][1]}} & {1'b0, p[n], 1'b0})) ^ {10{e[n][i][2]}};
        row[2*n+i] = 16'({!q[9], q[8:0]}) << (2 * i);         // 符号位取反，再统一减一个常数
        kc = kc - (16'd512 << (2 * i));
        if (i == 1) row[18+n][2] = e[n][1][2];
      end
      row[2*n+1][0] = e[n][0][2];                             // 取反加一的那个 1，放在 i = 1 那一行空着的最低位
    end
    row[27] = kc;
  end
  csa_tree #(.N(28), .WD(16)) u (.d(row), .s, .c);
  assign y = s + c;
endmodule
