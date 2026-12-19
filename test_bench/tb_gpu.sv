`timescale 1ns / 1ps

module tb_gpu #(
    parameter int NUM_BANKS = 4,
    parameter int NUM_ROWS = 8,
    parameter int MEM_BITS = 64,
    parameter int NUM_WARP_SLOTS = 4,
    parameter int WARP_SIZE = 4,
    parameter int NUM_REGS = 16,
    parameter int MAX_BLOCKS = 4,
    parameter int MAX_BLOCK_SIZE = 16,
    parameter int BLOCK_ID_BITS = $clog2(MAX_BLOCKS + 1),
    parameter int BLOCK_SIZE_BITS = $clog2(MAX_BLOCK_SIZE + 1),
    parameter int DATA_BITS = 16,
    parameter int INSTR_MEM_DEPTH = 256,
    parameter int INSTR_MEM_ADDR_BITS = $clog2(INSTR_MEM_DEPTH),
    parameter int INSTR_BITS = 32,
    parameter int MAX_CYCLES = 100000,
    parameter int MEM_DRAIN_CYCLES = 200,
    parameter int NUM_BLOCKS_TO_LAUNCH = 4,
    parameter int T_RL = 6,    // Change this to increase memory read latency time
    parameter int T_WL = 6     // Change this to increase memory write latency time
);

    localparam logic [4:0] OP_VLD  = 5'b10010;
    localparam logic [4:0] OP_VST  = 5'b10011;
    localparam logic [4:0] OP_HALT = 5'b11111;

    logic clk = 1'b0;
    logic rstn;
    logic kernel_launch_valid;
    logic [BLOCK_SIZE_BITS-1:0] num_threads_per_block;
    logic [BLOCK_ID_BITS-1:0] num_blocks;

    integer offline_cycles;
    integer online_cycles;
    integer online_loads;
    integer offline_loads;
    integer online_stores;
    integer offline_stores;
    integer online_issued;
    integer offline_issued;
    integer offline_idle;
    integer online_idle;

    logic [MEM_BITS-1:0] stable_output_rows [0:NUM_ROWS-1];

    time kernel_cycle_epoch; // For tracking the execution time for each kernel
    localparam int CLK_PERIOD_NS = 10;  // always #5 clock

    gpu #(
        .T_RL(T_RL),
        .T_WL(T_WL)
    )gpu_inst(
        .rstn(rstn),
        .clk(clk),
        .kernel_launch_valid(kernel_launch_valid),
        .num_threads_per_block(num_threads_per_block),
        .num_blocks(num_blocks)
    );

    always #5 clk = ~clk;

    function automatic real q8_8_to_real(input logic signed [DATA_BITS-1:0] x);
        q8_8_to_real = $itor($signed(x)) / 256.0;
    endfunction

    task automatic data_memory_dump;
        $display("\nDATA MEMORY DUMP");
        $display("Bank  Row     3           2           1           0");
        for (int bank = 0; bank < NUM_BANKS; bank++) begin
            for (int row = 0; row < NUM_ROWS; row++) begin
                $display(
                    "%1d    %2d     %9.5f   %9.5f   %9.5f   %9.5f",
                    bank, row,
                    q8_8_to_real(gpu_inst.data_mem_inst.mem_array[bank][row][63:48]),
                    q8_8_to_real(gpu_inst.data_mem_inst.mem_array[bank][row][47:32]),
                    q8_8_to_real(gpu_inst.data_mem_inst.mem_array[bank][row][31:16]),
                    q8_8_to_real(gpu_inst.data_mem_inst.mem_array[bank][row][15:0])
                );
            end
        end
    endtask

    task automatic vector_register_bank_dump;
        $display("\nVECTOR REGISTER DUMP");
        $display("Slot  Lane   V13      V14      V15      V0       V1       V2       V3       V4       V5       V6       V7       V8       V9");
        for (int s = 0; s < NUM_WARP_SLOTS; s++) begin
            for (int l = 0; l < WARP_SIZE; l++) begin
                $display(
                    "%2d    %2d    %7.4f  %7.4f  %7.4f  %7.4f  %7.4f  %7.4f  %7.4f  %7.4f  %7.4f  %7.4f  %7.4f  %7.4f  %7.4f",
                    s, l,
                    q8_8_to_real(gpu_inst.vector_reg_bank_inst.reg_bank[s][l][13]),
                    q8_8_to_real(gpu_inst.vector_reg_bank_inst.reg_bank[s][l][14]),
                    q8_8_to_real(gpu_inst.vector_reg_bank_inst.reg_bank[s][l][15]),
                    q8_8_to_real(gpu_inst.vector_reg_bank_inst.reg_bank[s][l][0]),
                    q8_8_to_real(gpu_inst.vector_reg_bank_inst.reg_bank[s][l][1]),
                    q8_8_to_real(gpu_inst.vector_reg_bank_inst.reg_bank[s][l][2]),
                    q8_8_to_real(gpu_inst.vector_reg_bank_inst.reg_bank[s][l][3]),
                    q8_8_to_real(gpu_inst.vector_reg_bank_inst.reg_bank[s][l][4]),
                    q8_8_to_real(gpu_inst.vector_reg_bank_inst.reg_bank[s][l][5]),
                    q8_8_to_real(gpu_inst.vector_reg_bank_inst.reg_bank[s][l][6]),
                    q8_8_to_real(gpu_inst.vector_reg_bank_inst.reg_bank[s][l][7]),
                    q8_8_to_real(gpu_inst.vector_reg_bank_inst.reg_bank[s][l][8]),
                    q8_8_to_real(gpu_inst.vector_reg_bank_inst.reg_bank[s][l][9])
                );
            end
        end
    endtask

    task automatic scalar_register_bank_dump;
        $display("\nSCALAR REGISTER DUMP");
        $display("Slot   S14      S15      S0       S1       S2       S3       S4       S5       S6       S7       S8");
        for (int s = 0; s < NUM_WARP_SLOTS; s++) begin
            $display(
                "%2d    %7.4f  %7.4f  %7.4f  %7.4f  %7.4f  %7.4f  %7.4f  %7.4f  %7.4f  %7.4f  %7.4f",
                s,
                q8_8_to_real(gpu_inst.scalar_reg_bank_inst.reg_bank[s][14]),
                q8_8_to_real(gpu_inst.scalar_reg_bank_inst.reg_bank[s][15]),
                q8_8_to_real(gpu_inst.scalar_reg_bank_inst.reg_bank[s][0]),
                q8_8_to_real(gpu_inst.scalar_reg_bank_inst.reg_bank[s][1]),
                q8_8_to_real(gpu_inst.scalar_reg_bank_inst.reg_bank[s][2]),
                q8_8_to_real(gpu_inst.scalar_reg_bank_inst.reg_bank[s][3]),
                q8_8_to_real(gpu_inst.scalar_reg_bank_inst.reg_bank[s][4]),
                q8_8_to_real(gpu_inst.scalar_reg_bank_inst.reg_bank[s][5]),
                q8_8_to_real(gpu_inst.scalar_reg_bank_inst.reg_bank[s][6]),
                q8_8_to_real(gpu_inst.scalar_reg_bank_inst.reg_bank[s][7]),
                q8_8_to_real(gpu_inst.scalar_reg_bank_inst.reg_bank[s][8])
            );
        end
    endtask

    // Intialize data memory
    task automatic initialize_data_memory;
        for (int bank = 0; bank < NUM_BANKS; bank++) begin
            for (int row = 0; row < NUM_ROWS; row++) begin
                gpu_inst.data_mem_inst.mem_array[bank][row] = '0;
            end
        end
        gpu_inst.data_mem_inst.mem_array[0][0] = 64'hFD1A_0000_FC40_0028;
        gpu_inst.data_mem_inst.mem_array[0][1] = 64'h01DC_FF46_025F_00AF;
        gpu_inst.data_mem_inst.mem_array[0][2] = 64'hFF5F_FFAC_0D00_F69A;
        gpu_inst.data_mem_inst.mem_array[0][3] = 64'h01BF_0E59_FEE9_024A;
        gpu_inst.data_mem_inst.mem_array[0][4] = 64'h03C0_0080_FEC0_0280;
        gpu_inst.data_mem_inst.mem_array[0][5] = 64'hFF3B_0496_01BA_FFC4;
        gpu_inst.data_mem_inst.mem_array[0][6] = 64'h0640_FF40_0120_FC00;
        gpu_inst.data_mem_inst.mem_array[0][7] = 64'h0728_FF5F_010F_02E5;
    endtask

    
    // Initialize instruction memory
    task automatic initialize_instruction_memory(input bit three_pass);
        for (int i = 0; i < INSTR_MEM_DEPTH; i++) begin
            gpu_inst.instr_mem_inst.mem_array[i] = {OP_HALT, {(INSTR_BITS-5){1'b0}}};
        end
        if (three_pass)
            $readmemb("kernels/instr_offline_sm.mem", gpu_inst.instr_mem_inst.mem_array, 0, 59);
        else
            $readmemb("kernels/instr_online_sm.mem", gpu_inst.instr_mem_inst.mem_array, 0, 50);
    endtask

    task automatic probability_sums(input string label);
        real sum;
        $display("\nSum of output probabilities for each logit");
        for (int blk = 0; blk < NUM_BLOCKS_TO_LAUNCH; blk++) begin
            sum = 0.0;
            for (int r = 0; r < 2; r++) begin
                for (int lane = 0; lane < WARP_SIZE; lane++) begin
                    sum = sum + q8_8_to_real(
                        gpu_inst.data_mem_inst.mem_array[1][blk*2+r][lane*DATA_BITS +: DATA_BITS]);
                end
            end
            $display("Block %0d: sum = %0.8f", blk, sum);
        end
    endtask

    task automatic run_kernel(
        input bit three_pass,
        input string label,
        output integer cycles,
        output integer issued,
        output integer loads,
        output integer stores,
        output integer idle
    );
        integer halt_count;
        begin
            $display("\n%s", label);

            // Stop the prior run; reset the warp contexts, scheduler, LSU, etc.
            @(posedge clk);
            rstn = 1'b0;
            kernel_launch_valid = 1'b0;
            num_blocks = '0;
            num_threads_per_block = '0;
            repeat (3) @(posedge clk);

            // Load data memory with our vector of logits and instr memory with the right kernel
            initialize_data_memory();
            initialize_instruction_memory(three_pass);

            cycles = 0;
            issued = 0;
            loads = 0;
            stores = 0;
            idle = 0;
            halt_count = 0;

            @(posedge clk);
            rstn = 1'b1;

            @(posedge clk);
            num_blocks = NUM_BLOCKS_TO_LAUNCH;
            num_threads_per_block = WARP_SIZE;
            kernel_launch_valid = 1'b1;
            @(posedge clk);
            cycles = 1;
            kernel_cycle_epoch = $time;
            kernel_launch_valid = 1'b0;

            // We are going to keep track of load, stores and kernel completion
            while ((halt_count < NUM_BLOCKS_TO_LAUNCH) && (cycles < MAX_CYCLES)) begin
                @(posedge clk);
                cycles = cycles + 1;

                if (gpu_inst.issue_valid === 1'b1) begin
                    issued = issued + 1;
                    case (gpu_inst.instr[31:27])
                        OP_VLD: loads = loads + 1;
                        OP_VST: stores = stores + 1;
                        OP_HALT:  halt_count = halt_count + 1;
                    endcase
                end else begin
                    idle = idle + 1;
                end
            end

            $display("\nKernel performance metrics");
            $display("Cycles:               %0d", cycles);
            $display("Time spent:           %0d ns", cycles*10);
            $display("Issued instructions:  %0d", issued);
            $display("Memory reads:         %0d", loads);
            $display("Memory writes:        %0d", stores);
            $display("No-issue cycles:      %0d", idle);

            // Let the clock cycle to complete pending memory writes
            @(posedge clk);
            repeat (MEM_DRAIN_CYCLES) @(posedge clk);
            probability_sums(label);
            scalar_register_bank_dump();
            vector_register_bank_dump();
            data_memory_dump();
        end
    endtask

    always @(posedge clk) begin
        // Admission event
        if (rstn && gpu_inst.admit_valid) begin
            $display(
                "Warp admission: cycle=%0d, slot=%0d, warp_id=%0d, block_id=%0d, block_dim=%0d",
                (($time - kernel_cycle_epoch) / CLK_PERIOD_NS) + 1,
                gpu_inst.admit_slot,
                gpu_inst.admit_warp_id,
                gpu_inst.admit_block_id,
                gpu_inst.admit_block_dim
            );
        end

        // Retirement event
        if (rstn && gpu_inst.issue_valid && gpu_inst.decoded_halt) begin
            $display(
                "Warp retirement: cycle=%0d, slot=%0d",
                (($time - kernel_cycle_epoch) / CLK_PERIOD_NS) + 1,
                gpu_inst.scheduled_warp_slot
            );
        end
    end

    initial begin
        rstn = 1'b0;
        kernel_launch_valid = 1'b0;
        num_blocks = '0;
        num_threads_per_block = '0;

        $dumpfile("gpu_benchmark.vcd");
        $dumpvars(0, tb_gpu);

        run_kernel(1'b1, "OFFLINE SOFTMAX", offline_cycles, offline_issued, offline_loads, offline_stores, offline_idle);
        run_kernel(1'b0, "ONLINE SOFTMAX", online_cycles, online_issued, online_loads, online_stores, online_idle);

        $display("\nBENCHMARK SUMMARY");
        $display("Metric                    Offline Softmax    Online Softmax");
        $display("Total cycles              %10d        %10d", offline_cycles, online_cycles);
        $display("Instructions issued       %10d        %10d", offline_issued, online_issued);
        $display("Vector loads              %10d        %10d", offline_loads, online_loads);
        $display("Vector stores             %10d        %10d", offline_stores, online_stores);
        $display("No-issue cycles           %10d        %10d", offline_idle, online_idle);
        
        $display("\nIMPROVEMENT METRICS");
        if (online_cycles > 0 && offline_cycles > 0) begin
            $display("Execution speedup:        %0.4fx", (1.0*offline_cycles)/online_cycles);
            $display("Cycle reduction:          %0.2f%%", (100.0*(offline_cycles-online_cycles))/offline_cycles);
            $display("Memory load reduction:    %0.2f%%", (100.0*(offline_loads-online_loads))/offline_loads);
        end
        $finish;
    end
endmodule
