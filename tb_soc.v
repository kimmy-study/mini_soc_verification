`timescale 1ns/1ps

module tb_soc;
  reg clk = 0;
  reg rst_n = 0;
  integer i;

  // 例化整颗 SoC 芯片（引脚只有时钟和复位！）
  mini_soc u_dut (
    .clk   (clk),
    .rst_n (rst_n)
  );

  always #5 clk = ~clk;

  // ------------------------------------------------------------
  // 1. 后门加载软件固件：测试“向 SRAM 写 0x12345678 再读回比对”
  //    真实工程里只需一行：$readmemh("boot.hex", u_dut.u_rom.mem);
  // ------------------------------------------------------------
  initial begin
    for (i = 0; i < 32; i = i + 1) u_dut.u_rom.mem[i] = 32'hF000_0000; // 默认填 HALT

    // [软件主程序]
    u_dut.u_rom.mem[0]  = 32'h2100_0010; // ADDI r1, r0, 0x0010  -> r1 = 0x0000_0010 (SRAM地址)
    u_dut.u_rom.mem[1]  = 32'h1200_1234; // LUI  r2, 0x1234      -> r2 = 0x1234_0000
    u_dut.u_rom.mem[2]  = 32'h2220_5678; // ADDI r2, r2, 0x5678  -> r2 = 0x1234_5678 (测试数据)
    u_dut.u_rom.mem[3]  = 32'h3210_0000; // SW   r2, (r1)        -> 写数据到 SRAM[0x10]
    u_dut.u_rom.mem[4]  = 32'h4310_0000; // LW   r3, (r1)        -> 从 SRAM[0x10] 读回 r3
    u_dut.u_rom.mem[5]  = 32'h1100_2000; // LUI  r1, 0x2000      -> r1 = 0x2000_0000 (暗号地址)
    u_dut.u_rom.mem[6]  = 32'h5320_000A; // BNE  r3, r2, 10      -> 若读回值 != 写入值，跳到 PC=10

    // [PASS 分支]
    u_dut.u_rom.mem[7]  = 32'h2200_0001; // ADDI r2, r0, 0x0001  -> r2 = 1 (PASS暗号)
    u_dut.u_rom.mem[8]  = 32'h3210_0000; // SW   r2, (r1)        -> 通知 Testbench：测试通过！
    u_dut.u_rom.mem[9]  = 32'hF000_0000; // HALT

    // [FAIL 分支 (PC=10)]
    u_dut.u_rom.mem[10] = 32'h1200_DEAD; // LUI  r2, 0xDEAD
    u_dut.u_rom.mem[11] = 32'h2220_BEEF; // ADDI r2, r2, 0xBEEF  -> r2 = 0xDEAD_BEEF (FAIL暗号)
    u_dut.u_rom.mem[12] = 32'h3210_0000; // SW   r2, (r1)        -> 通知 Testbench：测试失败！
    u_dut.u_rom.mem[13] = 32'hF000_0000; // HALT
  end

  // ------------------------------------------------------------
  // 2. 复位释放 + 超时看门狗（防 CPU 死循环挂死仿真）
  // ------------------------------------------------------------
  initial begin
    #22 rst_n = 1;
    #500;
    $display("[SOC_ERR] 仿真超时！CPU 可能卡死或未触发暗号寄存器。");
    $finish;
  end

  // ------------------------------------------------------------
  // 3. 总线监听器（Bus Snooper）+ 暗号寄存器（SIM_CTRL）判决
  // ------------------------------------------------------------
  always @(posedge clk) begin
    if (rst_n && u_dut.bus_req) begin
      if (u_dut.bus_we) begin
        $display("[BUS] t=%3t | WRITE addr=0x%08h data=0x%08h",
                 $time, u_dut.bus_addr, u_dut.bus_wdata);

        // 捕获软件写入 SIM_CTRL (0x2000_0000) 的判决暗号
        if (u_dut.bus_addr == 32'h2000_0000) begin
          if (u_dut.bus_wdata == 32'h0000_0001)
            $display("\n>>> [SOC_SIM] TEST PASSED! 固件完成 SRAM 读写自检！ <<<\n");
          else
            $display("\n>>> [SOC_SIM] TEST FAILED! 固件报错码=0x%08h <<<\n", u_dut.bus_wdata);
          $finish;
        end
      end else begin
        $display("[BUS] t=%3t | READ  addr=0x%08h data=0x%08h",
                 $time, u_dut.bus_addr, u_dut.bus_rdata);
        if (^u_dut.bus_rdata === 1'bx)
          $display("[BUS_WARN] 读回数据含不定态 X！");
      end
    end
  end
endmodule
