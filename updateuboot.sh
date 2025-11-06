# MDM2510 is still too premature for anything that's 'permanent'
# So I decided to store stuff that's needed to 'transform' a MDM2510 to Intuition in this file

# Add paths and names
fw_setenv bootdir '/intuition'
fw_setenv fpgaimage 'fpga.rbf.mkimage'
fw_setenv bootimage 'mdm2510.bin'

# Update the fpga load commands
fw_setenv mmc_fpgaload 'ext4load mmc 0:1 $loadaddr $bootdir/$fpgaimage; fpga loadmk 0 ${loadaddr}; run bridge_enable_handoff'
fw_setenv fpgaload 'run mmc_fpgaload'

# Update the rootfs load commands
fw_setenv mmcload 'ext4load mmc 0:1 $loadaddr $bootdir/$bootimage'
fw_setenv loadimg 'run mmcload'

# Update the actual boot command
fw_setenv bootcmd 'prepareboot; run fpgaload; run loadimg; bootm ${loadaddr}'

# Add tftp backup commands to load rootfs through tftp
# Commenting this ATM as this can only be accessed in an lab environment

# ip address, netmask and server ip need to be set before doing a tftp boot
# fw_setenv ipaddr '*.*.*.*'
# fw_setenv netmask '*.*.*.*'
# fw_setenv serverip '*.*.*.*'

# add the tftp bootup command
# fw_setenv boottftp 'tftp $loadaddr $fpgaimage; fpga loadmk 0 $loadaddr; tftp $loadaddr $bootimage; bootm $loadadd

# you can trigger the boot by using 
# run boottftp