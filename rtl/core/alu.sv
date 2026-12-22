// 单周期运算单元，同时给出分支比较的结果。每个发射口有两个：E1 的早期 ALU 和 E3 的晚期 ALU
module alu import rv_pkg::*; (
  input  alu_t        op,
  input  logic [2:0]  f3,
  input  logic [31:0] a, b, link,
  output logic [31:0] y,
  output logic [31:0] sum,
  output logic        taken
);
  logic [31:0] ash, bx, lb, sr, sin, sll;
  logic        eq, lt;
  always_comb case (op.sh)
    2'd0: ash = a; 2'd1: ash = {a[30:0], 1'b0}; 2'd2: ash = {a[29:0], 2'b0}; default: ash = {a[28:0], 3'b0};
  endcase
  assign bx = b ^ {32{op.sub}};
  assign sum = ash + bx + 32'(op.sub);
  assign eq = a == b;
  assign lt = {a[31] ^ ~op.uns, a[30:0]} < {b[31] ^ ~op.uns, b[30:0]};     // 有符号比较 = 符号位取反以后的无符号比较
  assign taken = f3[0] ^ (f3[2] ? lt : eq);

  assign lb = (op.onehot ? (32'd1 << b[4:0]) : b) ^ {32{op.invb}};
  // 左移 = 位反转 + 右移 + 位反转
  always_comb for (int i = 0; i < 32; i++) sin[i] = op.right ? a[i] : a[31-i];
  assign sr = 32'($signed({op.arith & a[31], sin}) >>> b[4:0]);
  always_comb for (int i = 0; i < 32; i++) sll[i] = op.right ? sr[i] : sr[31-i];

  always_comb begin
    case (op.rsel)
      R_SUM:   y = sum;
      R_LOGIC: y = op.lop == 2'd0 ? a ^ lb : op.lop == 2'd1 ? a | lb : a & lb;
      R_SHIFT: y = sll;
      R_LINK:  y = link;
      default: case (op.misc)
        3'd0:    y = {31'd0, lt};
        3'd1:    y = {31'd0, sr[0]};
        3'd2:    y = {{24{a[7]}}, a[7:0]};
        3'd3:    y = {{16{a[15]}}, a[15:0]};
        default: y = {16'd0, a[15:0]};
      endcase
    endcase
  end
endmodule
