// 自研 UART（APB 从设备）：8 数据位、无校验、1 停止位，波特率可编程，收发各一个 FIFO，两种中断
//   0x00 DATA    写：发送；读：[7:0] 数据，[31]=1 表示没有数据
//   0x04 STATUS  [0] 发送 FIFO 满 [1] 全部发完 [2] 接收 FIFO 空 [3] 接收溢出 [4] 帧错误（[3][4] 写 1 清零）
//   0x08 DIV     每个 bit 的时钟数 - 1
//   0x0C IE      [0] 收到数据 [1] 发送 FIFO 空
//   0x10 LEVEL   [15:0] 发送 FIFO 个数 [31:16] 接收 FIFO 个数
module uart #(parameter int TXA = 6, parameter int RXA = 9) (
  input  logic        clk, rst,
  input  logic [15:0] div_rst,                         // DIV 的复位值
  input  logic        psel, penable, pwrite,
  input  logic [7:0]  paddr,
  input  logic [31:0] pwdata,
  output logic        pready,
  output logic [31:0] prdata,
  input  logic        rxd,
  output logic        txd,
  output logic        irq
);
  logic        wr, rdp;
  logic [15:0] div;
  logic [1:0]  ie;
  logic        ovf, ferr;
  assign pready = 1'b1;
  assign wr  = psel && penable && pwrite;
  assign rdp = psel && penable && !pwrite && paddr[4:2] == 3'd0;

  // ---------- 发送 ----------
  logic         tf_full, tf_empty, tf_pop;
  logic [7:0]   tf_q;
  logic [TXA:0] tf_n;
  uart_fifo #(.AW(TXA)) u_tf (.clk, .rst, .push(wr && paddr[4:2] == 3'd0 && !tf_full), .d(pwdata[7:0]), .pop(tf_pop), .q(tf_q), .n(tf_n), .full(tf_full), .empty(tf_empty));
  logic [15:0]  tcnt;
  logic [3:0]   tbit;                          // 还剩几个 bit
  logic [9:0]   tsh;
  assign tf_pop = tbit == 0 && !tf_empty;
  always_ff @(posedge clk) begin
    if (rst) begin txd <= 1'b1; tbit <= '0; tcnt <= '0; tsh <= '1; end
    else begin
      txd <= tbit == 0 ? 1'b1 : tsh[0];
      if (tf_pop) begin tsh <= {1'b1, tf_q, 1'b0}; tbit <= 4'd10; tcnt <= div; end
      else if (tbit != 0) begin
        if (tcnt == 0) begin tcnt <= div; tsh <= {1'b1, tsh[9:1]}; tbit <= tbit - 4'd1; end
        else tcnt <= tcnt - 16'd1;
      end
    end
  end

  // ---------- 接收 ----------
  (* ASYNC_REG = "TRUE" *) logic [1:0] sync;
  logic [2:0]   hist;
  logic         rx;
  always_ff @(posedge clk) begin
    if (rst) begin sync <= '1; hist <= '1; rx <= 1'b1; end
    else begin
      sync <= {sync[0], rxd};
      hist <= {hist[1:0], sync[1]};
      rx   <= (hist[0] & hist[1]) | (hist[1] & hist[2]) | (hist[0] & hist[2]);    // 三取二，滤掉毛刺
    end
  end
  logic [15:0]  rcnt;
  logic [3:0]   rbit;
  logic [7:0]   rsh;
  logic         ract, rpush, rx_d;
  logic         rf_full, rf_empty;
  logic [7:0]   rf_q;
  logic [RXA:0] rf_n;
  uart_fifo #(.AW(RXA)) u_rf (.clk, .rst, .push(rpush && !rf_full), .d(rsh), .pop(rdp && !rf_empty), .q(rf_q), .n(rf_n), .full(rf_full), .empty(rf_empty));
  always_ff @(posedge clk) begin
    rpush <= 1'b0;
    rx_d  <= rx;
    if (rst) begin ract <= 1'b0; ovf <= 1'b0; ferr <= 1'b0; rcnt <= '0; rbit <= '0; end
    else begin
      if (wr && paddr[4:2] == 3'd1) begin if (pwdata[3]) ovf <= 1'b0; if (pwdata[4]) ferr <= 1'b0; end
      if (!ract) begin
        if (rx_d && !rx) begin ract <= 1'b1; rbit <= '0; rcnt <= {1'b0, div[15:1]}; end   // 起始位：先走半个 bit
      end else if (rcnt != 0) rcnt <= rcnt - 16'd1;
      else begin
        rcnt <= div;
        rbit <= rbit + 4'd1;
        if (rbit == 0) begin if (rx) ract <= 1'b0; end                                     // 假起始位
        else if (rbit <= 4'd8) rsh <= {rx, rsh[7:1]};
        else begin ract <= 1'b0; if (rx) rpush <= 1'b1; else ferr <= 1'b1; end
      end
      if (rpush && rf_full) ovf <= 1'b1;
    end
  end

  // ---------- 寄存器 ----------
  always_ff @(posedge clk) begin
    if (rst) begin div <= div_rst; ie <= '0; end
    else if (wr) case (paddr[4:2])
      3'd2: div <= pwdata[15:0];
      3'd3: ie  <= pwdata[1:0];
      default: ;
    endcase
    irq <= !rst && ((ie[0] && !rf_empty) || (ie[1] && tf_empty));
  end
  always_comb case (paddr[4:2])
    3'd0:    prdata = {rf_empty, 23'd0, rf_empty ? 8'd0 : rf_q};
    3'd1:    prdata = {27'd0, ferr, ovf, rf_empty, tf_empty && tbit == 0, tf_full};
    3'd2:    prdata = {16'd0, div};
    3'd3:    prdata = {30'd0, ie};
    3'd4:    prdata = {16'(rf_n), 16'(tf_n)};
    default: prdata = '0;
  endcase
endmodule

module uart_fifo #(parameter int AW = 4) (
  input  logic        clk, rst, push, pop,
  input  logic [7:0]  d,
  output logic [7:0]  q,
  output logic [AW:0] n,
  output logic        full, empty
);
  (* ram_style = "distributed" *) logic [7:0] mem [0:(1<<AW)-1];
  logic [AW-1:0] wp, rp;
  assign q = mem[rp];
  assign full = n[AW];
  assign empty = n == 0;
  always_ff @(posedge clk) begin
    if (rst) begin wp <= '0; rp <= '0; n <= '0; end
    else begin
      if (push) wp <= wp + 1'b1;
      if (pop)  rp <= rp + 1'b1;
      n <= n + (AW+1)'(push) - (AW+1)'(pop);
    end
    if (push) mem[wp] <= d;
  end
endmodule
