module signal_generator #(
    parameter int PULSE_ADDR_WIDTH = 16,
    parameter int ENV_ADDR_WIDTH   = 12,
    parameter int DAC_WIDTH        = 16,
    parameter int PHASE_WIDTH      = 32
)(
    input  logic                        clk,
    input  logic                        rst_n,

    // 1. Trigger Interface
    input  logic                        sg_instruction_valid,
    input  logic [PULSE_ADDR_WIDTH-1:0] sg_pulse_addr,
    output logic                        sg_ready,

    // 2. Host Slow-Path BRAM Write Port
    input  logic                        env_wr_en,
    input  logic [ENV_ADDR_WIDTH-1:0]   env_wr_addr,
    input  logic signed [DAC_WIDTH-1:0] env_wr_i,
    input  logic signed [DAC_WIDTH-1:0] env_wr_q,

    // 3. Carrier & Pulse Configuration
    input  logic [PHASE_WIDTH-1:0]      cfg_carrier_phase_inc,
    input  logic [13:0]                 cfg_phase_offset,
    input  logic [15:0]                 cfg_pulse_length,

    // 4. High-Speed DAC Output Stream
    output logic signed [DAC_WIDTH-1:0] dac_data_out,
    output logic                        dac_valid_out
);

    // Stage 1: Dual-Port Pulse Envelope Memory (BRAM)
    logic signed [DAC_WIDTH-1:0] env_i_mem [0:(1<<PULSE_ADDR_WIDTH)-1];
    logic signed [DAC_WIDTH-1:0] env_q_mem [0:(1<<PULSE_ADDR_WIDTH)-1];

    always_ff @(posedge clk) begin
        if (env_wr_en) begin
            env_i_mem[{{(PULSE_ADDR_WIDTH-ENV_ADDR_WIDTH){1'b0}}, env_wr_addr}] <= env_wr_i;
            env_q_mem[{{(PULSE_ADDR_WIDTH-ENV_ADDR_WIDTH){1'b0}}, env_wr_addr}] <= env_wr_q;
        end
    end

    logic signed [DAC_WIDTH-1:0] current_env_i;
    logic signed [DAC_WIDTH-1:0] current_env_q;

    logic [PULSE_ADDR_WIDTH-1:0] read_ptr;
    logic [15:0]                 sample_counter;
    logic [15:0]                 active_pulse_length;
    logic [13:0]                 active_phase_offset;
    logic                        playing;
    logic                        mem_read_valid;

    // Stage 2: Phase-Coherent Carrier DDS + Virtual Z Offset
    logic [PHASE_WIDTH-1:0]      carrier_phase;
    wire  [PHASE_WIDTH-1:0]      effective_phase;
    logic signed [DAC_WIDTH-1:0] carrier_i;
    logic signed [DAC_WIDTH-1:0] carrier_q;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) carrier_phase <= '0;
        else        carrier_phase <= carrier_phase + cfg_carrier_phase_inc;
    end

    assign effective_phase = carrier_phase + {active_phase_offset, {(PHASE_WIDTH-14){1'b0}}};

    sincos_lut #(
        .PHASE_WIDTH(12),
        .DATA_WIDTH(DAC_WIDTH)
    ) u_carrier_lut (
        .clk      (clk),
        .phase_in (effective_phase[PHASE_WIDTH-1 -: 12]),
        .cos_out  (carrier_i),
        .sin_out  (carrier_q)
    );

    // Stage 3: Q1.15 Fixed-Point Upconversion (Continuous Wires for Icarus Compatibility)
    wire signed [32:0] mix_diff = ({{17{current_env_i[15]}}, current_env_i} * {{17{carrier_i[15]}}, carrier_i}) -
                                  ({{17{current_env_q[15]}}, current_env_q} * {{17{carrier_q[15]}}, carrier_q});
    wire signed [17:0] mix_scaled = mix_diff[32:15];

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            playing             <= 1'b0;
            sg_ready            <= 1'b1;
            read_ptr            <= '0;
            sample_counter      <= '0;
            active_pulse_length <= '0;
            active_phase_offset <= '0;
            dac_data_out        <= '0;
            dac_valid_out       <= 1'b0;
            current_env_i       <= '0;
            current_env_q       <= '0;
            mem_read_valid      <= 1'b0;
        end else begin
            dac_valid_out <= 1'b0;
            dac_data_out  <= '0;

            if (sg_instruction_valid && sg_ready) begin
                playing             <= 1'b1;
                sg_ready            <= 1'b0;
                read_ptr            <= sg_pulse_addr;
                sample_counter      <= '0;
                active_pulse_length <= cfg_pulse_length;
                active_phase_offset <= cfg_phase_offset;
                mem_read_valid      <= 1'b0;
            end else if (playing) begin
                current_env_i  <= env_i_mem[read_ptr];
                current_env_q  <= env_q_mem[read_ptr];
                mem_read_valid <= 1'b1;
                read_ptr       <= read_ptr + 1'b1;

                if (mem_read_valid) begin
                    if (mix_scaled > 18'sd32767)
                        dac_data_out <= 16'sd32767;
                    else if (mix_scaled < -18'sd32768)
                        dac_data_out <= -16'sd32768;
                    else
                        dac_data_out <= mix_scaled[15:0];

                    dac_valid_out  <= 1'b1;
                    sample_counter <= sample_counter + 1'b1;

                    if (sample_counter == active_pulse_length - 16'd1) begin
                        playing        <= 1'b0;
                        sg_ready       <= 1'b1;
                        mem_read_valid <= 1'b0;
                    end
                end
            end
        end
    end

endmodule