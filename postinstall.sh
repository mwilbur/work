#!/bin/sh
mntPoint=$2
fpga_image_file=ste6903.rbf.mkimage.bz2
# /boot is currently the firmware location as specified in the mdm251x.json file
echo "Unzipping and renaming fpga image file.. under /boot dir"
bunzip2 -fk $mntPoint/boot/$fpga_image_file
mv $mntPoint/boot/ste6903.rbf.mkimage $mntPoint/boot/Fpga_mdm2510_01.rbf.mkimage

