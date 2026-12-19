`timescale 1ns / 1ps
/*
1. The scheduler is responsible for selecting warps that are already resident in warp slots to run on the execution
units.
2. A separate warp admitter module is responsible for taking a pending warp and assigning it to an empty resident warp slot.
3. A warp slot can either contain a valid resident warp
   warp_slot_empty_mask[i] = 0
   or be empty
   warp_slot_empty_mask[i] = 1
4. When a kernel starts, all resident warp slots are initially empty. The admitter available slots with pending warps.
5. A warp resident in a valid warp slot can either be ready for execution or stalled due to a memory access or another dependency.
6. The scheduler only selects slots for which:
   warp_slot_empty_mask[scan_slot_ptr] = 0
   and
   warp_slot_ready_mask[scan_slot_ptr] = 1
*/
module scheduler #(
    parameter int NUM_WARP_SLOTS    = 4,                        // Number of resident warps. Design decision.
    parameter int SLOT_BITS         = $clog2(NUM_WARP_SLOTS)
)(
    input logic clk,
    input logic rstn,
    input logic [NUM_WARP_SLOTS-1:0] warp_slot_empty_mask,    // Readiness state flag for each warp slot
    input logic [NUM_WARP_SLOTS-1:0] warp_slot_ready_mask,    // Ready or stalled flag for a warp in a slot

    output logic [SLOT_BITS-1:0] scheduled_warp_slot,     // Next warp to be executed
    output logic issue_valid              // A ready warp was found in a valid slot in this cycle
);
    
    logic [SLOT_BITS-1:0] scan_slot_ptr;    // Internal counter register
    
    // Cycle through all the warps
    always @(posedge clk or negedge rstn) begin
        if(!rstn) begin
            // On reset, start from the first warp slot
            scheduled_warp_slot <= 2'b00;
            scan_slot_ptr <= 2'b00;
            issue_valid <= 1'b0;
        end else begin
            // Clear flag at the start of clock cycle
            issue_valid <= 1'b0;
            
            // If a warp is resident in the slot and the warp is ready, schedule it for execution
            if (!warp_slot_empty_mask[scan_slot_ptr] && warp_slot_ready_mask[scan_slot_ptr]) begin
                issue_valid <= 1'b1;
                scheduled_warp_slot <= scan_slot_ptr;
            end
            
            // Check the next slot in the next cycle
            scan_slot_ptr <= scan_slot_ptr + 1'b1;
        end
    end
endmodule