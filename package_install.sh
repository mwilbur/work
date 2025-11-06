#!/bin/bash

#===============================================================================================================
#  Globals.
#===============================================================================================================
LOG=/common/install.log

temp_dir=$(pwd)

export temp_dir
trap "cd $temp_dir/.. && /bin/rm -rf $temp_dir/ || echo 'Cleanup failed' >> $LOG" 0

update_slot=$1

file_list=""
update_dev=""
MPL_ACTIVE=1

#This will be changed to 1 once gargoyle/OTA is updated
check_personality_slot_conflict=0

#===============================================================================================================
# Begin Functions
#===============================================================================================================
log()
{
    LOG="$1"
    shift
    DTG=`date "+%D-%R:%S"`
    echo -e "$DTG -- $*" >>$LOG
}

log_and_report()
{
    LOG="$1"
    shift
    errlev="$1"
    shift
    /bin/echo $*;
    DTG=`date "+%D-%R:%S"`
    echo -e "$DTG -- $*" >>$LOG
}

tool_check()
{
    command -v md5sum >/dev/null 2>&1 || error_exit "$LOG" 1 "Command not found: md5sum"
    command -v flashcp >/dev/null 2>&1 || error_exit "$LOG" 1 "Command not found: flashcp"
}


##################################################################
# <sermon>
# These are functions that I wrote for the original v3315
# installation script that have been moved into the v3315 root
# filesystem for setting up MPL.  In an ideal world, I would have
# one copy in this repository, copy them to both the v3315 and
# 2510 root filesystems and then source them - all to avoid
# copy-pasta.  However, that introduces a test burden that I do not
# want to take on - namely, going back to verify no regressions were
# introduced in the v3315.  There is no automated testing for that
# and it is an organizational quaggmire.
# </sermon>
##################################################################

hex_to_dec() {
    # If this isn't self-obfuscating, I don't know what is
    # It:
    #   1. Takes the input argument and chops off the leading 0x
    #   2. Uses double bracket magic in the shell to covert base
    echo $((16#${1#0x}))
}

file_exists() {
    if [ ! -f "$1" ]; then
        error_exit "ERROR! $2 file $1 does not exist!"
    fi
}

file_size() {
    echo "$(stat -c %s "$1")"
}

check_uboot_magic() {
    # 27051956 with endian swap
    uboot_magic=654645590
    header=$(hex_to_dec "$(dd if="$1" bs=4 count=1 2>/dev/null | hexdump -v -e '1/1 "%02x"')")
    if (( header != uboot_magic )); then
        echo "bad"
    else
        echo "good"
    fi
}

#checks to see if the file ($1) is a valid uboot image
#exits if it isn't valid
is_uboot_file() {
    file_uboot=$(check_uboot_magic "$1")
    if [ "$file_uboot" != "good" ]; then
        error_exit "Bad u-boot magic in $2.  Aborting"
    fi
}

# Read the $mtdfile (usually /proc/mtd) and find the partition (e.g. mtd10)
# for a given label, usually fpga0, img1, and the like
partition_from_label() {
    echo "$(awk "/$1/ { split(\$0,m,\":\"); print m[1]}" $mtdfile)"
}

# Small wrapper.
flash_image() {
    echo "Writing $1 to /dev/$2" >>"$LOG"
    flashcp "$1" /dev/"$2"
    if [ $? -ne 0 ]; then
        error_exit "Error flashing $1 to /dev/$2"
    fi
}

# Using MD5, compare a file that was to be written to a flash parition with
# the original file.  The stuff with dd to compute the target_md5 is to speed things
# up as reading a byte at a time is very slow.  This just reads out the file in
# 1024 byte blocks (rounding up) and then uses dd on stdin with bs=1 to get the
# exact image.

validate_image() {
    echo "Validating $1 written to /dev/$2" >>"$LOG"
    source_size=$(file_size "$1")
    block_count=$(awk "BEGIN { printf \"%d\", ($source_size / 1024) + 1 }")
    source_md5=$(md5sum "$1" | cut -d' ' -f1)
    target_md5=$(dd if=/dev/"$2" bs=1024 count="$block_count" 2>/dev/null | dd bs=1 count="$source_size" 2>/dev/null | md5sum | cut -d' ' -f1)
    if [  "$source_md5" != "$target_md5" ]; then
        error_exit "FLASHED CONTENT DOES NOT MATCH FILE CONTENT"
    fi
}

error_exit()
{
    LOG="$1"
    shift
    log_and_report $LOG syslog.err $2
    exit $1
}

get_kernel_cmdline_param()
{
    echo $(cat /proc/cmdline | sed -r "s/.*$1=(\S+).*/\1/" ) 
}

get_uboot_env_variable()
{
    # The awk snippet removes any leading or trailing space
    # https://unix.stackexchange.com/questions/102008/how-do-i-trim-leading-and-trailing-whitespace-from-each-line-of-some-output
    echo $(/usr/bin/fw_printenv -n $1 | tail -1 | awk '{$1=$1};1')
}

get_mtd_partition_from_label()
{
    label=$1
    echo $(cat /proc/mtd | awk "/$label/ { sub(\":\",\"\",\$1); print \$1 }")
}
#===============================================================================================================
# End Functions
#===============================================================================================================

#===============================================================================================================
#                                                   M A I N
#===============================================================================================================

#===============================================================================================================
#  Print package installation beginning to log file.
#===============================================================================================================
>$LOG;
log_and_report "$LOG" syslog.info "=========  Intuition rootfs Package Installation script starting  ========="

#===============================================================================================================
#  Basic sanity checks
#===============================================================================================================

#================================= BEGIN SANITY CHECKS ==========================================================

##===============================================================================================================
##  Ensure the kernel commandline has the required parameters
##===============================================================================================================
current_mode=$(get_kernel_cmdline_param selMode)
current_slot=$(get_kernel_cmdline_param selSlot)

if [ -z $current_mode -o -z $current_slot ]; then
    error_exit "$LOG" 1 "Package Install: Missing expected kernel command-line parmeters selMode and selSlot."
fi

##===============================================================================================================
##  Ensure the u-boot environment as the required variables
##===============================================================================================================
active_mode=$(get_uboot_env_variable activemode)
active_mode=$(get_uboot_env_variable activemode)

if [ -z "$active_mode" ]; then
    error_exit "$LOG" 1 "U-Boot environment variable 'activemode' is missing."
fi

active_slot=$(get_uboot_env_variable activeslot_mode$current_mode)

if [ -z $active_mode -o -z $active_slot ]; then
    error_exit "$LOG" 1 "Package Install: Missing expected u-boot environment variables activemode activeslot_mode$current_mode"
fi

##===============================================================================================================
##  Determine hardware model number and using the boardModel.xlate file the board family.
##===============================================================================================================
echo "Determining board model/hardware family:  " | awk '{printf "%-62s", $0}'
if [ -e "/proc/board_info/model_number" ]; then
    boardModelNumber=`/bin/cat /proc/board_info/model_number`
fi;
log $LOG "Board Model: $boardModelNumber"
if [ -z "$boardModelNumber" ]; then
    echo -e "FAILED"
    error_exit $LOG 1 "Package Install: Cannot determine hardware model number, installation aborted."
fi;
if [ ! -f "boardModel.xlate" ]; then
    echo -e "FAILED"
    error_exit $LOG 1 "Package Install: File not found: boardModel.xlate, installation aborted."
fi
hwFamilyFromModelNumber=`/bin/egrep "^$boardModelNumber " boardModel.xlate | /usr/bin/awk '{print $2}'`
log $LOG "Hardware Family: $hwFamily"
if [ -z "$hwFamilyFromModelNumber" ]; then
    echo -e "FAILED"
    error_exit $LOG 1 "Package Install: Cannot determine hardware family from model number, installation aborted."
fi
hwFamilyFromXML=`grep hardware_family package_summary.xml | sed -n 's|[^<]*<hardware_family>\([^<]*\)</hardware_family>[^<]*|\1|gp'`
if [ -z "$hwFamilyFromXML" ]; then
    echo -e "FAILED"
    error_exit $LOG 1 "Package Install: Cannot determine hardware family from package_summary.xml, installation aborted."
fi
if [ "$hwFamilyFromModelNumber" != "$hwFamilyFromXML" ]; then
    echo -e "FAILED"
    error_exit $LOG 1 "Package Install: Package is not for this hardware family."
fi
echo -e "DONE"

##===============================================================================================================
##  Ensure we have all the files identified in the install_file_map, all are not zero length.
##===============================================================================================================
echo "Ensure we have all required files:  " | awk '{printf "%-62s", $0}'
while read srcFname targFname srcFsize targFmode targFowner targFgroup targFileHW; do
    #===========================================================================================================
    #  Parse values from map file line.
    #===========================================================================================================
    if [ "$srcFname" = "DIRECTORY" -o "$srcFname" = "SYMLINK" ]; then
        continue
    fi
    if [ ! -f $srcFname ]; then
        echo -e "FAILED"
        error_exit $LOG 1 "Package Install: Required file not found in package: $srcFname, installation aborted."
    fi;
    if [ -f $srcFname -a ! -s $srcFname ]; then
        echo -e "FAILED"
        error_exit $LOG 1 "Package Install: Required file is zero length in package: $srcFname, installation aborted."
    fi;
done <install_file_map
echo -e "DONE"

##===============================================================================================================
##  Do not update if the current mode and slot is not "verified" What
##  is a verified mode and slot?  We will say a mode and slot is
##  verified if modem software (scripts, applications, etc) have
##  provided feedback that a mode and slot have successfully booted.
##
##  This feedback is provided via u-boot environment variables in
##  non-volatile storage.  It cannot be determined by kernel
##  commandline parameters alone.
##
##  For example, suppose we are in mode 0 (whatever that is) and have
##  booted into the slot into which new software has been installed.
##  Without loss of generality, let's say that is slot 1.
##
##  The kernel command line communicates we are attempting to run from
##  a new slot with SlotChanged=1.  Once the terminal software is
##  satisfied this boot is successful and the new active slot we expect
##  the u-boot variables
## 
##  tryotherslot == 0
##  activeslot_mode0 == 1 (selSlot)
##  activemode == 0 (selMode)
##
##  This is how modem software provided feedback that a slot has been
##  verified.  Note that once software us provided this feedback, the
##  kernel commandline parameters will not change until a subsequent
##  reboot.  Therefore they are not reliable on their own to determine
##  if the modem is using a verified build
##===============================================================================================================
active_mode=$(get_uboot_env_variable activemode)
active_slot=$(get_uboot_env_variable activeslot_mode$current_mode)

if [ $current_slot != $active_slot -o $current_mode != $active_mode ]; then
    error_exit "$LOG" 1 "Package Install: Cannot install if current installation is unverified."
fi    

##===============================================================================================================
##  update_slot is now the first parameter to this script.  It use to
##  be the device name of the partition to be updated with roootfs
##  files.  But that doesn't make sense anymore for the MDM2510.
##
##  On the MDM3315, there were 4 slots [0,1,2,3].  Slots 0 and 1 were
##  for mode 0 and slots 2 and 3 were for mode 1.
##
##  That doesn't really map to the MDM2150.  So we just say the slot
##  needs to be 0 or 1.  Just simpler that way.
## 
##===============================================================================================================

if [ "$update_slot" -lt 0 ] && [ "$update_slot" -gt 1 ]; then
    error_exit "$LOG" 1 "Package Install: FAILED, invalid update slot: $update_slot."
fi

if [ $update_slot = $current_slot ]; then
    error_exit "$LOG" 1 "Package Install: FAILED, cannot update current slot."
fi

#===============================================================================================================
#  Print package info, U-Boot info before installation begins to a log file.
#===============================================================================================================
log $LOG "========= Package and bootloader U-Boot environment details before installation begins ========="

#-CRAP_ALERT: What if pkgstat or fw_printenv aren't found?
if [ -x "/usr/sbin/pkgstat" ]; then
    pkgstat=$(/usr/sbin/pkgstat -l)
    log "$LOG" "pkgstat -l : ${pkgstat}"
fi
if [ -x "/usr/bin/fw_printenv" ]; then
    fw_printenv=$(/usr/bin/fw_printenv | grep -e active -e try -e mode_)
    log "$LOG" "fw_printenv : ${fw_printenv}"
fi

##==============================================================================================================
##  Parse options from command line provided by Gargoyle.
##  Filter out the -f options and put them into a "pseudo-array", a string of space-separated strings.
##  Then create a new command line containing only the position-defined parameters.
##==============================================================================================================

position_params=""

while [ $# -gt 0 ]
do
    while getopts f: flag;
    do
        case $flag in
            f)
            file_list="${file_list} $OPTARG"
            ;;
        esac
    done
    shift $((OPTIND -1)); OPTIND=0

    if [ $1 ]; then
        position_params="${position_params} $1"
        shift
    fi
done

set -- $position_params
update_dev=$2
update_mode=$3
nmsFileHash=$4
forceInstall=$5

##==============================================================================================================
##  Process parameters from command line
##==============================================================================================================
if [ -z "$nmsFileHash" ]; then
    if [ -f "mdm251x_rootfs_urt_5.2.0.0-29231.pkg" ]; then
        nmsFileHash=`sha512sum "mdm251x_rootfs_urt_5.2.0.0-29231.pkg" 2>/dev/null | awk '{print $1}'`
    elif [ -f "../mdm251x_rootfs_urt_5.2.0.0-29231.pkg" ]; then
        nmsFileHash=`sha512sum "../mdm251x_rootfs_urt_5.2.0.0-29231.pkg" 2>/dev/null | awk '{print $1}'`
    else
        error_exit $LOG 1 "Package Install: File hash not supplied."
    fi
fi
if [ `printf "%s" "$nmsFileHash" | wc -c` != 128 ]; then
    error_exit $LOG 1 "Package Install: File hash is not a valid SHA-512 checksum: $nmsFileHash."
fi

if [ -n "$forceInstall" ]&& [ "$forceInstall" = "force" ];then
    force=true
else
    force=false
fi

##===============================================================================================================
##  Unlike other Evolution/Velocity/Intution, the update_dev parameter indicates the device where
##  the directories for the software live.  All modes and slots should live on the same device / partition
##  other than those that might be in SPI Flash
##===============================================================================================================
if [ -z "$update_dev" ]; then
    error_exit "$LOG" 1 "Package Install: Partition device not specified."
fi
if [ ! -b "$update_dev" ]; then
    error_exit "$LOG" 1 "Package Install: Partition device is not a block special device: $update_dev."
fi

#===============================================================================================================
#  Ensure correct personality and slots
#===============================================================================================================

# The MDM2510 MPL can house up to 2 personalities, with each
# personality using 2 installation slots.  It requires storage beyond
# that of the SPI flash.  For the MDM2510, that means an SD card.
#
# Frankly, the necessity of the steps below are not clear to me.  What
# is a 'personality_slot'?  What is being checked or what error is being
# caught?
#
# Working backwards, the error_exits happen if
# - activemode is not a number
# - an attempt is made to "mix 'n match"
#   - mode N slot 0 == intution and mode N slot 1 != intution
#   - mode N slot 0 != intution and mode N slot 0 == intution
# - attempt is made to install a mode who's mode_N string is one of
#   - int, vel, dlg, evo
#
# The MDM2510 will never have vel or evo
#
# Furthermore, this install script is for Intution.  Can we ever
# expect to be given a dialog package to install into the "other"
# slot?
#
# In otherwords, I'm really not convienced the stuff below is really
# needed.  I'll leave it in for now but will likely delete it.
#
# ======================= BEGIN UNNCESSARY STUFF (?)  ========================
#Get the currently active personality
active_personality_mode=$active_mode

# Check if activemode exists, and is valid
if ! [[ -n "${active_personality_mode}" ]]; then
    echo "WARNING: active personality mode not set, using default value of 0." | tee -a "$LOG"
    active_personality_mode=0
fi

if ! [[ "$active_personality_mode" =~ ^[0-9]+$ ]]; then
    error_exit "$LOG" 1 "ERROR! Active personality mode is not a valid number."
fi
inactive_personality_mode=$((1 - active_personality_mode))

modes_str=()
#Find the information about the current personalities on the modem
modes_str[0]=$(get_uboot_env_variable mode_0)
modes_str[1]=$(get_uboot_env_variable mode_1)

log "$LOG" "Personality Mode info:"
log "$LOG" "-- Active Personality Mode: $active_personality_mode"
log "$LOG" "-- Personality 1: ${modes_str[0]}"
log "$LOG" "-- Personality 2: ${modes_str[1]}"

expected_personality_slot=1
# set the expected personality slot based on the upgrade slot
if [ "$update_slot" -eq 0 ] || [ "$update_slot" -eq 1 ]; then
    expected_personality_slot=0
elif [ "$update_slot" -eq 2 ] || [ "$update_slot" -eq 3 ]; then
    expected_personality_slot=1
fi

log "$LOG" "-- Expected personality slot index: $expected_personality_slot"
log "$LOG" "-- Expected to install for Personality slot: $(($expected_personality_slot + 1))"

personality_slot_set=0
#If the active personality mode is not set then we assume a new Intuition personality install.
if [ -z "$expected_personality_slot" ] || [ -z "${modes_str[$expected_personality_slot]}" ]; then
    personality_slot_set=1
    log "$LOG" "Personality mode cannot be determined, assuming new Intuition personality install as Personality $((expected_personality_slot + 1))."
else
    case "${modes_str[$expected_personality_slot]}" in
        "int")
            log "$LOG" "Intuition is in Personality $((expected_personality_slot + 1))."
            if [ "$active_personality_mode" != "$expected_personality_slot" ]; then
                log "$LOG" "WARNING: Installing Intuition in Personality $((expected_personality_slot + 1)) but it is not currently active."
            fi
            personality_slot_set=1
            ;;
        "vel"|"evo"|"dlg")
            log "$LOG" "${modes_str[$expected_personality_slot]} is installed in Personality $((expected_personality_slot + 1))."
            if [ "$forceInstall" ] || [ "$check_personality_slot_conflict" -eq 0 ]; then
                log "$LOG" "WARNING: Overwriting ${modes_str[$expected_personality_slot]} in Personality $((expected_personality_slot + 1)) with Intuition."
                personality_slot_set=1
            else
                error_exit "$LOG" 1 "ERROR! Cannot overwrite existing ${modes_str[$expected_personality_slot]} personality."
            fi
            ;;
        *)
            error_exit "$LOG" 1 "ERROR! Unknown Personality $((expected_personality_slot + 1)): ${modes_str[$expected_personality_slot]}"
            ;;
    esac
fi

# Check if the slot to be updated is a valid one based on personality slot, if one was set
if [ "$personality_slot_set" -eq 0 ] ; then
    error_exit "$LOG" 1  "ERROR! Personality slot cannot be determined."
fi
# ======================= END UNNCESSARY STUFF(?) ========================

#================================= END SANITY CHECKS ==========================================================

#=======================================================================
#  Determine location for installation
#
#  I don't anticipate installing Intuition into SPI flash as an actual
#  use case.  Should I really bother handling it?
#
#  For more on the role of the mode_<N>_loc idea, see
# 
#  https://confluence.idirect.net/display/NEB/CAP-61+-+MDM2510+Intuition
#
#=======================================================================

mode_loc=$(get_uboot_env_variable mode_${current_mode}_loc)
if [ $mode_loc != mmc -a $mode_loc != spi ]; then
    error_exit "$LOG" 1 "ERROR! Unknown location for mode $current_mode"
fi

if [ $mode_loc = spi ]; then
    fpga=$(get_mtd_partition_from_label slot$active_slot-0)
    sw=$(get_mtd_partition_from_label slot$active_slot-1)
    
    echo "Install fpga to $fpga and SW to $sw"
else
    #=================================================================
    #  See if device is mounted.  If not, mount it.  It both cases
    #  (mounted or not) somehow we'll need to find and (for
    #  convenience) store the directory where the files are saved for
    #  modes and slots
    #  ===============================================================
    unmount_when_done=0
    sd_mount=$(mount | grep $update_dev | awk '{print $3}')
    if [ -z "$sd_mount" ]; then
	sd_mount=$(mktemp -d sd.XXXXXX)
	mount "$update_dev" "$sd_mount" || error_exit "$LOG" 1 "Failed to mount device: $update_dev"
	unmount_when_done=1
    fi


    mode_name=$(get_uboot_env_variable mode_$current_mode)
    fpga_filename=$(get_uboot_env_variable fpgaimage)
    software_filename=$(get_uboot_env_variable bootimage)
    bootdir=$sd_mount/.$mode_name/slot$update_slot
    if [ ! -d "$bootdir" ]; then
	mkdir "$bootdir" || error_exit "$LOG" 1 "Failed to create directory: $bootdir"
    fi

 
    #=============================================================
    # It would be wonderful if the file names (image.bin and
    # ste6903.rbf.mkimage.bz2) could be somehow "templatized".
    # However that requries more hackery in the rmtpkg.py scripts
    # ============================================================
    
    cp image.bin $bootdir/$software_filename
    bzcat ste6903.rbf.mkimage.bz2 > $bootdir/$fpga_filename
fi

#============================================================================================
# The mdm251x_bootloader
# https://vault.idirect.net/projects/URP/repos/mdm251x_bootloader/browse
# (more specifically, https://vault.idirect.net/projects/URP/repos/mdm251x_bootloader/browse)
# contains all the selection logic for MPL.  But, it should also work for legacy Dialog
# on the MDM2510.  If the u-boot environment variable "trymode" is missing, u-boot considers
# the modem single-personality
#
#       res = do_prepareboot_spl(bootargs);
#       if (res != 0)
#       {
#               return res;
#       }
#       res = do_prepareboot_mpl(bootargs);
#       if (res != 0)
#       {
#               return res;
#       }
#
# int do_prepareboot_mpl(char* bootargs)
# {
#     charp = getenv("trymode");
#     if (charp == NULL)
#     {
#           return 1;
#     }
# ===========================================================================================

if [ -f u-boot.img ]; then
    # the u-boot image is in the package archive
    # check which slot was used.  this is no longer necessarily the same "slot" used for
    # the fpga and root filesystem.
    #
    # See the following email from April 4, 2025:
    # 
    # > After some more thought this week, I have decided the only
    # > reasonable path for the MDM2510 with respect to the variables
    # > activebuild and tryotherbuild which, on non-mpl have the job of
    # > controlling both from which flash bank is used to boot and which
    # > is used to update and validate / "try", we will have to use the
    # > following rule:
    #
    # > All future u-boot updates will need to be
    # > compatible with all the personalities and slots installed.
    # > i.e. there can no longer be a tight association of u-boot with
    # > what is used to operate the modem.  The reasons are completely
    # > pragmatic: space.  The preloader, which what is always run from
    # > flash location 0, can only load the next stage of u-boot from
    # > one of two locations.  And, it would consume space and add
    # > complexity to try to have a "third-stage" bootloader.  Yes, this
    # > introduces its own complexity, but I think it is the lesser of
    # > two evils.

    # > The role of activebuild and tryotherbuild for future versions of
    # > both Dialog and Intuition shall be to control what flash bank is
    # > used to update u-boot, if any, for a given installation package.
    #
    # No replies were received so it's what we're going with
    #
    # Here's the u-boot logic
    #
    # if ((activebuild == 0 && tryotherbuild == 0) || (activebuild == 1 && tryotherbuild == 1))
    #   if ((activebuild == 0 && tryotherbuild == 0) || (activebuild == 1 && tryotherbuild == 1))
    #   {
    #           bootbank = 0;
    #           setenv("bootbank", "0");
    #   }
    #   else
    #   {
    #           bootbank = 1;
    #           setenv("bootbank", "1");
    #   }

    uboot_activebuild=$(get_uboot_env_variable activebuild)
    uboot_tryotherbuild=$(get_uboot_env_variable tryotherbuild)
    if [ \( $uboot_activebuild = 0 -a $uboot_tryotherbuild = 0 \) -o \
         \( $uboot_activebuild = 1 -a $uboot_tryotherbuild = 1 \) ]; then
        uboot_upgradebank=1
    else
        uboot_upgradebank=0
    fi

    # Should we update u-boot?  None of the other platforms seem to
    # do any checks and just install unconditionally, so we will do the
    # same.

    uboot_mtd=$(get_mtd_partition_from_label uboot$uboot_upgradebank)
    echo "Install u-boot to $uboot_mtd"

    # Makesure u-boot.img is at least a uimage file
    # Exits if it does not
    is_uboot_file u-boot.img "u-boot image"

    # Flash it
    flash_image u-boot.img $uboot_mtd
    validate_image u-boot.img $uboot_mtd

    echo "u-boot updated successfully"
fi

if [ "$unmount_when_done" -eq 1 ]; then
    umount "$sd_mount" || error_exit "$LOG" 1 "Failed to unmount device: $update_dev"
    rmdir "$sd_mount" || error_exit "$LOG" 1 "Failed to remove temporary mount directory: $sd_mount"
fi

