// 每个口"能不能发"（只看自己）→ 这拍一共发射几条（从 0 口开始连续的几个），只输出其中第 B 位。
// 单独成模块并保持层次：发射条数是全核最晚的信号之一，不这样写，综合会让各位互相借用，把一级逻辑拆成三四级串起来。
(* keep_hierarchy = "yes" *)
module cnt_bit #(parameter int W = 3, parameter int B = 0) (
  input  logic [W-1:0] g,
  output logic         o
);
  always_comb begin
    logic go;
    go = 1'b1; o = 1'b0;
    for (int i = 0; i < W; i++) begin
      go = go & g[i];
      if (go) o = (((i + 1) >> B) & 1) != 0;
    end
  end
endmodule
