
`timescale 1ns/1ps

/* Admit a warp if:
 1. We do not have a kernel launch event
 2. A kernel is active
 2. We have pending unadmitted blocks
 3. Current warp slot pointer is empty
*/
module admitter #(
    parameter int WARP_SIZE       = 4,
    parameter int NUM_WARP_SLOTS  = 4,
    parameter int MAX_BLOCKS = 4,
    parameter int MAX_BLOCK_SIZE = 16,

    parameter int SLOT_BITS       = $clog2(NUM_WARP_SLOTS),
    parameter int WARP_BITS    = $clog2(WARP_SIZE),
    parameter int BLOCK_ID_BITS = $clog2(MAX_BLOCKS + 1),
    parameter int BLOCK_SIZE_BITS = $clog2(MAX_BLOCK_SIZE + 1)
)(
    input logic clk,
    input logic rstn,

    // Kernel launch event - this is a strobed signal
    input logic kernel_launch_valid,

    // Kernel launch parameters
    input logic [BLOCK_SIZE_BITS-1:0] num_threads_per_block,
    input logic [BLOCK_ID_BITS-1:0] num_blocks,

    // From WCM
    input logic [NUM_WARP_SLOTS-1:0] warp_slot_empty_mask,

    // To WCM and register banks
    output logic admit_valid,
    output logic [SLOT_BITS-1:0] admit_slot,
    output logic [BLOCK_ID_BITS-1:0] admit_block_id,
    output logic [WARP_BITS-1:0] admit_warp_id, // To be used if not all warps in a block can be resident at the same time
    output logic [BLOCK_SIZE_BITS-1:0] admit_block_dim,
    output logic [WARP_SIZE-1:0] admit_active_mask
);

    localparam int MAX_NUM_THREADS = 16;

    logic [BLOCK_SIZE_BITS-1:0] cfg_threads_per_block;  // Store number of threads per block requested
    logic [BLOCK_ID_BITS-1:0] cfg_num_blocks;         // Store number of thread blocks requested

    logic kernel_active;    // Kernel is active

    logic [BLOCK_ID_BITS:0] block_id_counter;               // Track block count
    logic [WARP_BITS-1:0] warp_id_counter;   // Track warp_id within block
    logic [SLOT_BITS-1:0] slot_id_ptr;          // Cycle through slots in SM 0->1->2->3->0

    logic [WARP_BITS:0] num_warps_per_block; // How many warps can we get from this block?

    assign num_warps_per_block = (cfg_threads_per_block + WARP_SIZE - 1) / WARP_SIZE;
    assign admit_valid = !kernel_launch_valid && kernel_active && (block_id_counter < cfg_num_blocks) && warp_slot_empty_mask[slot_id_ptr];
    assign admit_slot        = slot_id_ptr;
    assign admit_block_id    = block_id_counter;
    assign admit_warp_id     = warp_id_counter;
    assign admit_block_dim   = cfg_threads_per_block;

    always @(*) begin
        admit_active_mask = '0;
        
        // Only activate lanes that will be occupied by a thread
        for (int l = 0; l < WARP_SIZE; l++) begin
            if ((warp_id_counter * WARP_SIZE + l) < int'(cfg_threads_per_block)) begin
                admit_active_mask[l] = 1'b1;
            end
        end
    end

    always @(posedge clk or negedge rstn) begin
        if (!rstn) begin
            slot_id_ptr        <= '0;
            block_id_counter     <= '0;
            warp_id_counter      <= '0;

            cfg_threads_per_block <= '0;
            cfg_num_blocks        <= '0;
            kernel_active        <= 1'b0;
        end

        // Kernel launch event
        else if (kernel_launch_valid) begin
            cfg_threads_per_block <= num_threads_per_block;
            cfg_num_blocks <= num_blocks;

            block_id_counter <= '0;
            warp_id_counter <= '0;
            slot_id_ptr <= '0;

            kernel_active <= (num_threads_per_block <= MAX_NUM_THREADS); // Guard against more than 16 threads
        end

        // Kernel already launched is is now executing
        else if (kernel_active && (block_id_counter < cfg_num_blocks)) begin

            // Round-robin slot selection
            if (slot_id_ptr == NUM_WARP_SLOTS - 1)
                slot_id_ptr <= '0;  // Loop back around
            else
                slot_id_ptr <= slot_id_ptr + 1'b1;  // Move on to next slot

            // Advance admission counters
            if (admit_valid) begin
                // Last warp belonging to current block
                if (warp_id_counter == num_warps_per_block - 1'b1) begin
                    warp_id_counter <= '0;
                    block_id_counter <= block_id_counter + 1'b1;
                end
                else begin
                    warp_id_counter <= warp_id_counter + 1'b1;
                end
            end
        end
    end
endmodule