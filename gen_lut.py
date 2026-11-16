import numpy as np

PHASE_WIDTH = 12
DATA_WIDTH = 16

num_entries = 2**PHASE_WIDTH
# Max positive value for 16-bit signed integer is 32767
max_val = (2**(DATA_WIDTH-1)) - 1 

with open("cos_lut.mem", "w") as f_cos, open("sin_lut.mem", "w") as f_sin:
    for i in range(num_entries):
        angle = 2 * np.pi * i / num_entries
        
        cos_val = int(np.round(max_val * np.cos(angle)))
        sin_val = int(np.round(max_val * np.sin(angle)))
        
        # Format as 4-character uppercase hex, applying bitwise AND for two's complement
        f_cos.write(f"{cos_val & 0xFFFF:04X}\n")
        f_sin.write(f"{sin_val & 0xFFFF:04X}\n")