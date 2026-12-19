`timescale 1ns/1ps

module data_mem #(
    parameter int NUM_BANKS     = 4,
    parameter int NUM_ROWS      = 8,
    parameter int NUM_SUBWORDS  = MEM_BITS / DATA_BITS,

    parameter int BANK_BITS     = $clog2(NUM_BANKS),
    parameter int ROW_BITS      = $clog2(NUM_ROWS),
    
    parameter int MEM_BITS     = 64,
    parameter int DATA_BITS    = 16,
    parameter int TAG_BITS     = 3,

    // Timing parameters (in clock cycles)
    parameter int T_RL = 6, // Read data appears on the bus T_RL clock cycles after read command was issued
    parameter int T_WL = 6  // Write data appears in memory T_WL clock cycles after write command was issued
)(
    input  logic    clk,
    input  logic    rstn,
    
    // From controller
    input  logic req_valid,
    input  logic req_type,
    input  logic [TAG_BITS-1:0] req_tag,
    input  logic [BANK_BITS-1:0] req_bank,
    input  logic [ROW_BITS-1:0] req_row,
    input  logic [NUM_SUBWORDS-1:0] subword_mask,
    input  logic [MEM_BITS-1:0] wdata,

    // To controller
    output logic req_ready,
    output logic [MEM_BITS-1:0] rdata,
    output logic [TAG_BITS-1:0] rdata_tag,
    output logic rdata_valid
);
    // Memory commands
    localparam logic CMD_READ  = 1'b0;
    localparam logic CMD_WRITE = 1'b1;

    // Mask to keep track of busy banks
    logic [NUM_BANKS-1:0] bank_busy;

    // Memory array
    logic [MEM_BITS-1:0] mem_array [0:NUM_BANKS-1][0:NUM_ROWS-1];

    // Metadata for each read command: validity flag and read data
    logic [T_RL-1:0]            rd_pipeline_valid;
    // logic [BANK_BITS-1:0]       rd_bank_pipe [0:T_RL-1];
    // logic [ROW_BITS-1:0]        rd_addr_pipe [0:T_RL-1];
    // logic [TAG_BITS-1:0]       rd_tag_pipe  [0:T_RL-1];
    logic [T_RL-1:0][BANK_BITS-1:0]       rd_bank_pipe;
    logic [T_RL-1:0][ROW_BITS-1:0]        rd_addr_pipe;
    logic [T_RL-1:0][TAG_BITS-1:0]       rd_tag_pipe;

    // Metadata for each write command: validity flag, write data and final destination
    logic [T_WL-1:0]            wd_pipeline_valid;
    // logic [BANK_BITS-1:0]       wd_bank_pipe [0:T_WL-1];
    // logic [ROW_BITS-1:0]        wd_addr_pipe [0:T_WL-1];
    // logic [MEM_BITS-1:0]       wd_data_pipe [0:T_WL-1];
    // logic [NUM_SUBWORDS-1:0]    wd_mask_pipe [0:T_WL-1];
    logic [T_WL-1:0][BANK_BITS-1:0]       wd_bank_pipe;
    logic [T_WL-1:0][ROW_BITS-1:0]        wd_addr_pipe;
    logic [T_WL-1:0][MEM_BITS-1:0]       wd_data_pipe;
    logic [T_WL-1:0][NUM_SUBWORDS-1:0]    wd_mask_pipe;

    // Evaluate whether memory can honor read/write commands
    assign req_ready = rstn && !bank_busy[req_bank];

    // Read/Write operations
    always @(posedge clk or negedge rstn) begin
        if (!rstn) begin
            rd_pipeline_valid <= '0;
            wd_pipeline_valid <= '0;
            bank_busy <= '0;
            
            // Explicitly flush read/write pipelines
            for (int i = 0; i < T_RL; i++) begin
                rd_bank_pipe[i] <= '0;
                rd_addr_pipe[i] <= '0;
                rd_tag_pipe[i]  <= '0;
            end
            for (int i = 0; i < T_WL; i++) begin
                wd_bank_pipe[i] <= '0;
                wd_addr_pipe[i] <= '0;
                wd_data_pipe[i] <= '0;
                wd_mask_pipe[i] <= '0;
            end
        end else begin
            // Advance read conveyor belt
            rd_pipeline_valid <= {rd_pipeline_valid[T_RL-2:0], (req_valid && req_ready && (req_type == CMD_READ))};
            // for (int i = T_RL-1; i > 0; i--) begin
            //     rd_bank_pipe[i] <= rd_bank_pipe[i-1];
            //     rd_addr_pipe[i] <= rd_addr_pipe[i-1];
            //     rd_tag_pipe[i]  <= rd_tag_pipe[i-1];
            // end

            // for (int i = 0; i < T_RL; i++) begin
            //     rd_bank_pipe[i] <= rd_bank_pipe[i-1];
            //     rd_addr_pipe[i] <= rd_addr_pipe[i-1];
            //     rd_tag_pipe[i]  <= rd_tag_pipe[i-1];
            // end

            for (int i = 0; i < T_RL; i++) begin
                rd_bank_pipe[i + 1] <= rd_bank_pipe[i];
                rd_addr_pipe[i + 1] <= rd_addr_pipe[i];
                rd_tag_pipe[i + 1]  <= rd_tag_pipe[i];
            end

            // Advance write conveyor belt
            wd_pipeline_valid <= {wd_pipeline_valid[T_WL-2:0], (req_valid && req_ready && (req_type == CMD_WRITE))};

            // for (int i = 0; i < T_WL; i++) begin
            //     wd_bank_pipe[i] <= wd_bank_pipe[i-1];
            //     wd_addr_pipe[i] <= wd_addr_pipe[i-1];
            //     wd_data_pipe[i] <= wd_data_pipe[i-1];
            //     wd_mask_pipe[i] <= wd_mask_pipe[i-1];
            // end

            for (int i = 0; i < T_WL; i++) begin
                wd_bank_pipe[i + 1] <= wd_bank_pipe[i];
                wd_addr_pipe[i + 1] <= wd_addr_pipe[i];
                wd_data_pipe[i + 1] <= wd_data_pipe[i];
                wd_mask_pipe[i + 1] <= wd_mask_pipe[i];
            end

            // On handshake, capture incoming read or write request
            if (req_valid && req_ready) begin
                case (req_type)
                    CMD_READ: begin
                        // Place values into the entrance (index 0) of the read pipeline
                        rd_bank_pipe[0] <= req_bank;
                        rd_addr_pipe[0] <= req_row;
                        rd_tag_pipe[0] <= req_tag;

                        // Mark the bank as busy
                        bank_busy[req_bank] <= 1'b1;
                    end
                    
                    CMD_WRITE: begin                    
                        // Place values into the entrance (index 0) of the write pipeline
                        wd_bank_pipe[0] <= req_bank;
                        wd_addr_pipe[0] <= req_row;
                        wd_data_pipe[0] <= wdata;
                        wd_mask_pipe[0] <= subword_mask;
                        
                        // Mark the bank as busy
                        bank_busy[req_bank] <= 1'b1;
                    end                  
                endcase
            end 
            
            // // No memory request, so put 0s in the first slot for each pipe
            // else begin
            //     rd_bank_pipe[0] <= '0;
            //     rd_addr_pipe[0] <= '0;
            //     rd_tag_pipe[0] <= '0;

            //     wd_bank_pipe[0] <= '0;
            //     wd_addr_pipe[0] <= '0;
            //     wd_data_pipe[0] <= '0;
            //     wd_mask_pipe[0] <= '0;                
            // end

            // Push write data into memory using write mask and release bank using look-ahead logic
            if (wd_pipeline_valid[T_WL-2]) begin
                if (wd_mask_pipe[T_WL-2][0])
                    mem_array[wd_bank_pipe[T_WL-2]][wd_addr_pipe[T_WL-2]][15:0] <= wd_data_pipe[T_WL-2][15:0];

                if (wd_mask_pipe[T_WL-2][1])
                    mem_array[wd_bank_pipe[T_WL-2]][wd_addr_pipe[T_WL-2]][31:16] <= wd_data_pipe[T_WL-2][31:16];

                if (wd_mask_pipe[T_WL-2][2])
                    mem_array[wd_bank_pipe[T_WL-2]][wd_addr_pipe[T_WL-2]][47:32] <= wd_data_pipe[T_WL-2][47:32];

                if (wd_mask_pipe[T_WL-2][3])
                    mem_array[wd_bank_pipe[T_WL-2]][wd_addr_pipe[T_WL-2]][63:48] <= wd_data_pipe[T_WL-2][63:48];
            
                bank_busy[wd_bank_pipe[T_WL-2]] <= 1'b0;
            end
                           
            // Release bank after read is complete using look-ahead logic
            if (rd_pipeline_valid[T_RL-2]) begin
                bank_busy[rd_bank_pipe[T_RL-2]] <= 1'b0;
            end
        end
    end

    // Feed the end of the read conveyor belt out back out to the real world
    assign rdata = mem_array[rd_bank_pipe[T_RL-1]][rd_addr_pipe[T_RL-1]];
    assign rdata_valid = rd_pipeline_valid[T_RL-1];
    assign rdata_tag = rd_tag_pipe[T_RL-1];
endmodule