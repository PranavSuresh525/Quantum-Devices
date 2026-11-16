module fast_feedback_fsm #(
    parameter int PULSE_ADDR_WIDTH = 16
)(
    input  logic clk,
    input  logic rst_n,
    
    // 1. Inputs from Threshold Classifier
    input  logic trigger_correction,
    input  logic qubit_state,          // 0 = Ground |0>, 1 = Excited |1>
    
    // 2. Routing Matrix Configuration (Driven by Slow-Path AXI-Lite)
    // The host processor pre-loads these registers before the experiment
    input  logic [PULSE_ADDR_WIDTH-1:0] lut_pulse_id_ground,
    input  logic [PULSE_ADDR_WIDTH-1:0] lut_pulse_id_excited,
    input  logic [15:0]                 cooldown_cycles,
    
    // 3. Output to Signal Generator (SG) Block
    output logic                        sg_instruction_valid,
    output logic [PULSE_ADDR_WIDTH-1:0] sg_pulse_addr,
    input  logic                        sg_ready
);

    typedef enum logic [1:0] {
        STATE_IDLE     = 2'b00,
        STATE_DISPATCH = 2'b01,
        STATE_COOLDOWN = 2'b10
    } fsm_state_t;

    fsm_state_t current_state, next_state;
    logic [15:0] timer;

    // State Register
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            current_state <= STATE_IDLE;
        end else begin
            current_state <= next_state;
        end
    end

    // Next State Logic
    always_comb begin
        next_state = current_state; // Default hold

        case (current_state)
            STATE_IDLE: begin
                if (trigger_correction && sg_ready) begin
                    next_state = STATE_DISPATCH;
                end
            end
            
            STATE_DISPATCH: begin
                // Unconditionally move to cooldown after 1 clock cycle dispatch
                next_state = STATE_COOLDOWN;
            end
            
            STATE_COOLDOWN: begin
                if (timer == cooldown_cycles) begin
                    next_state = STATE_IDLE;
                end
            end
            
            default: next_state = STATE_IDLE;
        endcase
    end

    // Datapath & Output Logic
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sg_instruction_valid <= 1'b0;
            sg_pulse_addr        <= '0;
            timer                <= '0;
        end else begin
            // Default pulse to 0
            sg_instruction_valid <= 1'b0;
            
            case (next_state)
                STATE_IDLE: begin
                    timer <= '0;
                end
                
                STATE_DISPATCH: begin
                    // Hardware Routing Matrix: Select pulse based on quantum state
                    if (qubit_state == 1'b1) begin
                        sg_pulse_addr <= lut_pulse_id_excited;
                    end else begin
                        sg_pulse_addr <= lut_pulse_id_ground;
                    end
                    
                    sg_instruction_valid <= 1'b1; // Trigger the Signal Generator
                end
                
                STATE_COOLDOWN: begin
                    timer <= timer + 1;
                end
            endcase
        end
    end

endmodule