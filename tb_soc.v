`timescale 1ns/1ps

module tb_soc;
  reg clk = 0;
  reg rst_n = 0;
  integer i;
  integer bus_err_cnt = 0;
  reg [31:0] last_err_addr = 32'd0;

  mini_soc u_dut (
    .clk   (clk),
    .rst_n (rst_n)
  );

  always #5 clk = ~clk;

  // --- 极简汇编辅助函数（避免手拼 32 位十六进制机器码出错）---
  function [31:0] LUI (input [3:0] rd, input [15:0] imm);
    LUI  = {4'h1, rd, 4'h0, 4'h0, imm};
  endfunction
  function [31:0] ADDI(input [3:0] rd, input [3:0] rs, input [15:0] imm);
    ADDI = {4'h2, rd, rs,   4'h0, imm};
  endfunction
  function [31:0] SW  (input [3:0] rd, input [3:0] rs, input [15:0] off);
    SW   = {4'h3, rd, rs,   4'h0, off};
  endfunction
  function [31:0] LW  (input [3:0] rd, input [3:0] rs, input [15:0] off);
    LW   = {4'h4, rd, rs,   4'h0, off};
  endfunction
  function [31:0] BNE (input [3:0] rd, input [3:0] rs, input [15:0] target);
    BNE  = {4'h5, rd, rs,   4'h0, target};
  endfunction
  function [31:0] BEQ (input [3:0] rd, input [3:0] rs, input [15:0] target);
    BEQ  = {4'h6, rd, rs,   4'h0, target};
  endfunction

  // ------------------------------------------------------------
  // 1. 后门加载外设与总线错误测试固件
  //    寄存器约定：r0=恒0, r1=外设基址, r2=写入/预期值, r3=读回值
  // ------------------------------------------------------------
  initial begin
    for (i = 0; i < 64; i = i + 1) u_dut.u_rom.mem[i] = 32'hF000_0000;

    // [测试 1] RW (LOAD) 与 RO (VAL) 属性检查
    u_dut.u_rom.mem[0]  = LUI (1, 16'h1000);      // r1 = 0x1000_0000 (Timer基址)
    u_dut.u_rom.mem[1]  = ADDI(2, 0, 16'd5);      // r2 = 5
    u_dut.u_rom.mem[2]  = SW  (2, 1, 16'h0004);   // 写 LOAD(0x04) = 5（同步载入 VAL=5）
    u_dut.u_rom.mem[3]  = LW  (3, 1, 16'h0004);   // 读 LOAD(0x04) -> r3
    u_dut.u_rom.mem[4]  = BNE (3, 2, 16'd32);     // r3 != 5 跳 FAIL
    u_dut.u_rom.mem[5]  = ADDI(2, 0, 16'h0099);   // r2 = 0x99 (脏数据)
    u_dut.u_rom.mem[6]  = SW  (2, 1, 16'h0008);   // 故意写只读寄存器 VAL(0x08) = 0x99
    u_dut.u_rom.mem[7]  = LW  (3, 1, 16'h0008);   // 读 VAL(0x08) -> r3
    u_dut.u_rom.mem[8]  = ADDI(2, 0, 16'd5);      // r2 = 5 (VAL 不应被篡改)
    u_dut.u_rom.mem[9]  = BNE (3, 2, 16'd32);     // 若被篡改跳 FAIL

    // [测试 2] 启动倒计时 + 轮询 STAT + 测 W1C 写1清零
    u_dut.u_rom.mem[10] = ADDI(2, 0, 16'd1);      // r2 = 1
    u_dut.u_rom.mem[11] = SW  (2, 1, 16'h0000);   // 写 CTRL(0x00) = 1，启动倒计时
    u_dut.u_rom.mem[12] = LW  (3, 1, 16'h000C);   // [轮询起点] 读 STAT(0x0C) -> r3
    u_dut.u_rom.mem[13] = BEQ (3, 0, 16'd12);     // 若 DONE == 0，跳回 PC=12 继续等
    u_dut.u_rom.mem[14] = LW  (3, 1, 16'h0008);   // 倒计时完成，检查 VAL 是否归 0
    u_dut.u_rom.mem[15] = BNE (3, 0, 16'd32);     // 若 VAL != 0 跳 FAIL
    u_dut.u_rom.mem[16] = SW  (0, 1, 16'h000C);   // 写 STAT(0x0C) = 0 (W1C 应无效！)
    u_dut.u_rom.mem[17] = LW  (3, 1, 16'h000C);   // 读 STAT(0x0C) -> r3
    u_dut.u_rom.mem[18] = BEQ (3, 0, 16'd32);     // 若写 0 就清零了，跳 FAIL
    u_dut.u_rom.mem[19] = SW  (2, 1, 16'h000C);   // 写 STAT(0x0C) = 1 (r2 仍是 1，应清零！)
    u_dut.u_rom.mem[20] = LW  (3, 1, 16'h000C);   // 读 STAT(0x0C) -> r3
    u_dut.u_rom.mem[21] = BNE (3, 0, 16'd32);     // 若未清零，跳 FAIL

    // [测试 3] 非法地址访问测试（地址空洞 0x3000_0000）
    u_dut.u_rom.mem[22] = LUI (1, 16'h3000);      // r1 = 0x3000_0000 (未映射地址)
    u_dut.u_rom.mem[23] = LW  (3, 1, 16'h0000);   // 故意读非法地址 -> 触发硬件 bus_err
    u_dut.u_rom.mem[24] = LUI (2, 16'hBAD0);      // r2 = 0xBAD0_0000
    u_dut.u_rom.mem[25] = ADDI(2, 2, 16'hADD0);   // r2 = 0xBAD0_ADD0
    u_dut.u_rom.mem[26] = BNE (3, 2, 16'd32);     // 若未返回错误特征码，跳 FAIL

    // [PASS 分支]
    u_dut.u_rom.mem[27] = LUI (1, 16'h2000);      // r1 = 0x2000_0000 (SIM_CTRL)
    u_dut.u_rom.mem[28] = ADDI(2, 0, 16'd1);      // r2 = 1 (PASS 暗号)
    u_dut.u_rom.mem[29] = SW  (2, 1, 16'h0000);   // 写暗号汇报 PASS
    u_dut.u_rom.mem[30] = 32'hF000_0000;          // HALT

    // [FAIL 分支 (PC=32)]
    u_dut.u_rom.mem[32] = LUI (1, 16'h2000);
    u_dut.u_rom.mem[33] = LUI (2, 16'hDEAD);
    u_dut.u_rom.mem[34] = ADDI(2, 2, 16'hBEEF);   // r2 = 0xDEAD_BEEF (FAIL 暗号)
    u_dut.u_rom.mem[35] = SW  (2, 1, 16'h0000);   // 写暗号汇报 FAIL
    u_dut.u_rom.mem[36] = 32'hF000_0000;          // HALT
  end

  // 2. 复位释放 + 超时看门狗
  initial begin
    #22 rst_n = 1;
    #2000;
    $display("[SOC_ERR] 仿真超时！可能卡在 STAT 轮询死循环中。");
    $finish;
  end

  // 3. 总线监听器 + 非法地址错误统计 + 暗号判决
  always @(posedge clk) begin
    if (rst_n && u_dut.bus_req) begin
      // 实时捕获硬件总线错误信号 bus_err
      if (u_dut.bus_err) begin
        bus_err_cnt   = bus_err_cnt + 1;
        last_err_addr = u_dut.bus_addr;
        $display("[BUS_ERR] t=%4t | 捕获非法地址访问！addr=0x%08h we=%b -> 返回 0x%08h",
                 $time, u_dut.bus_addr, u_dut.bus_we, u_dut.bus_rdata);
      end else if (u_dut.bus_we) begin
        $display("[BUS]     t=%4t | WRITE addr=0x%08h data=0x%08h",
                 $time, u_dut.bus_addr, u_dut.bus_wdata);

        if (u_dut.bus_addr == 32'h2000_0000) begin
          if (u_dut.bus_wdata == 32'h0000_0001 && bus_err_cnt == 1 && last_err_addr == 32'h3000_0000)
            $display("\n>>> [SOC_SIM] TEST PASSED! Timer(RW/RO/W1C) 与非法地址报错全通过！ <<<\n");
          else
            $display("\n>>> [SOC_SIM] TEST FAILED! code=0x%08h, bus_err_cnt=%0d, err_addr=0x%08h <<<\n",
                     u_dut.bus_wdata, bus_err_cnt, last_err_addr);
          $finish;
        end
      end else begin
        $display("[BUS]     t=%4t | READ  addr=0x%08h data=0x%08h",
                 $time, u_dut.bus_addr, u_dut.bus_rdata);
      end
    end
  end
endmodule
