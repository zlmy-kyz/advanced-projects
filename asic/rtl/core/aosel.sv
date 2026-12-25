// 独热选择：N 路里选一路，与或结构。选哪一路早就知道、数据很晚才到的地方用它。
// 单独一个模块，综合时单独映射：里面没有译码，不会被换回又大又慢的 4 选 1 单元
module aosel #(parameter int N = 4, parameter int WD = 32) (input logic [N-1:0] s, input logic [N-1:0][WD-1:0] d, output logic [WD-1:0] y);
  always_comb begin
    y = '0;
    for (int i = 0; i < N; i++) y = y | (d[i] & {WD{s[i]}});
  end
endmodule
