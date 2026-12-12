module qubic_cmd_sequencer #(
    parameter int CMD_ADDR_WIDTH = 12,
    parameter int PHASE_WIDTH    = 32
)(
    input  logic                        clk,
    input  logic                        rst_n,

    // Control from Slow-Path HOI
    input  logic                        seq_start,
    input  logic                        seq_abort,
    input  logic [15:0]                 cfg_num_shots,
    input  logic [31:0]                 cfg_shot_period,
    input  logic [CMD_ADDR_WIDTH-1:0]   cfg_cmd_count,

    // Status to Slow-Path HOI
    output logic                        seq_busy,
    output logic                        seq_done,
    output logic [15:0]                 shots_completed,

    // Command Memory Write Port
    input  logic                        cmd_wr_en,
    input  logic [CMD_ADDR_WIDTH-1:0]   cmd_wr_addr,
    input  logic [127:0]                cmd_wr_data,

    // Real-Time Qubit State from Fast Path (for Conditional Commands)
    input  logic                        qubit_state,

    // Fast-Path Control & Parametric Outputs
    output logic                        tx_cmd_valid,
    output logic [15:0]                 tx_pulse_addr,
    output logic [15:0]                 tx_pulse_length,
    output logic [PHASE_WIDTH-1:0]      tx_carrier_phase_inc,
    output logic [13:0]                 tx_phase_offset,
    output logic                        rx_readout_trigger,
    output logic [15:0]                 rx_integration_length,
    output logic [PHASE_WIDTH-1:0]      rx_phase_increment,
    output logic [13:0]                 rx_phase_offset
);

    typedef enum logic [1:0] {
        STATE_IDLE  = 2'b00,
        STATE_FETCH = 2'b01,
        STATE_RUN   = 2'b10
    } fsm_state_t;

    fsm_state_t state, next_state;

    // 128-bit Command Memory (Inferred Block RAM — no reset on array)
    logic [127:0] cmd_mem [0:(1<<CMD_ADDR_WIDTH)-1];
    logic [127:0] cur_cmd;

    logic [23:0]               clock_timer;
    logic [31:0]               shot_timer;
    logic [CMD_ADDR_WIDTH-1:0] cmd_idx;

    // Continuous 128-bit QubiC Command Field Unpacking
    wire [23:0] cmd_trig_t  = cur_cmd[23:0];
    wire [11:0] cmd_start   = cur_cmd[35:24];
    wire [11:0] cmd_length  = cur_cmd[47:36];
    wire [23:0] cmd_freq    = cur_cmd[71:48];
    wire [13:0] cmd_phase   = cur_cmd[85:72];
    wire [7:0]  cmd_element = cur_cmd[93:86];
    wire        cmd_cond    = cur_cmd[96];

    wire cond_pass = (!cmd_cond) || (qubit_state == 1'b1);

    // 1. State Register & BRAM Write Port

    always_ff @(posedge clk) begin
        if (cmd_wr_en) begin
            cmd_mem[cmd_wr_addr] <= cmd_wr_data;
        end
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= STATE_IDLE;
        end else if (seq_abort) begin
            state <= STATE_IDLE;
        end else begin
            state <= next_state;
        end
    end

    
    // 2. Combinational Next-State Logic (Purely state transitions, no counters)
    
    always_comb begin
        next_state = state;

        case (state)
            STATE_IDLE: begin
                if (seq_start && (cfg_cmd_count > 0) && (cfg_num_shots > 0)) begin
                    next_state = STATE_FETCH;
                end
            end

            STATE_FETCH: begin
                next_state = STATE_RUN;
            end

            STATE_RUN: begin
                if (shot_timer >= cfg_shot_period - 32'd1) begin
                    if (shots_completed + 16'd1 >= cfg_num_shots) begin
                        next_state = STATE_IDLE;
                    end else begin
                        next_state = STATE_FETCH; // Loop next shot
                    end
                end else if ((cmd_idx < cfg_cmd_count) && (clock_timer >= cmd_trig_t)) begin
                    if (cmd_idx + 1'b1 < cfg_cmd_count) begin
                        next_state = STATE_FETCH;
                    end
                end
            end

            default: next_state = STATE_IDLE;
        endcase
    end

    
    // 3. Clocked Datapath, Timers & Pulse Dispatch
    
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            seq_busy              <= 1'b0;
            seq_done              <= 1'b0;
            shots_completed       <= '0;
            cmd_idx               <= '0;
            cur_cmd               <= '0;
            clock_timer           <= '0;
            shot_timer            <= '0;
            tx_cmd_valid          <= 1'b0;
            tx_pulse_addr         <= '0;
            tx_pulse_length       <= '0;
            tx_carrier_phase_inc  <= '0;
            tx_phase_offset       <= '0;
            rx_readout_trigger    <= 1'b0;
            rx_integration_length <= 16'd16;
            rx_phase_increment    <= '0;
            rx_phase_offset       <= '0;
        end else begin
            // Default 1-cycle trigger strobes to 0
            tx_cmd_valid       <= 1'b0;
            rx_readout_trigger <= 1'b0;

            if (seq_abort) begin
                seq_busy <= 1'b0;
            end else begin
                case (state)
                    STATE_IDLE: begin
                        if (seq_start && (cfg_cmd_count > 0) && (cfg_num_shots > 0)) begin
                            seq_busy        <= 1'b1;
                            seq_done        <= 1'b0;
                            shots_completed <= '0;
                            cmd_idx         <= '0;
                            clock_timer     <= '0;
                            shot_timer      <= '0;
                        end
                    end

                    STATE_FETCH: begin
                        cur_cmd     <= cmd_mem[cmd_idx];
                        clock_timer <= clock_timer + 24'd1;
                        shot_timer  <= shot_timer + 32'd1;
                    end

                    STATE_RUN: begin
                        clock_timer <= clock_timer + 24'd1;
                        shot_timer  <= shot_timer + 32'd1;

                        // Dispatch command when timestamp arrives
                        if ((cmd_idx < cfg_cmd_count) && (clock_timer >= cmd_trig_t)) begin
                            if (cond_pass) begin
                                if (cmd_element == 8'd0) begin
                                    tx_cmd_valid         <= 1'b1;
                                    tx_pulse_addr        <= {4'd0, cmd_start};
                                    tx_pulse_length      <= {4'd0, cmd_length};
                                    tx_carrier_phase_inc <= {cmd_freq, 8'd0};
                                    tx_phase_offset      <= cmd_phase;
                                end else if (cmd_element == 8'd1) begin
                                    rx_readout_trigger    <= 1'b1;
                                    rx_integration_length <= {4'd0, cmd_length};
                                    rx_phase_increment    <= {cmd_freq, 8'd0};
                                    rx_phase_offset       <= cmd_phase;
                                end
                            end
                            cmd_idx <= cmd_idx + 1'b1;
                        end

                        // End-of-shot boundary check
                        if (shot_timer >= cfg_shot_period - 32'd1) begin
                            shots_completed <= shots_completed + 16'd1;
                            if (shots_completed + 16'd1 >= cfg_num_shots) begin
                                seq_busy <= 1'b0;
                                seq_done <= 1'b1;
                            end else begin
                                cmd_idx     <= '0;
                                clock_timer <= '0;
                                shot_timer  <= '0;
                            end
                        end
                    end

                    default: ;
                endcase
            end
        end
    end

endmodule