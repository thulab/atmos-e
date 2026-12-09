#!/usr/bin/env bash
# 场景名称：集群写入测试
# 测试目的：验证多 ConfigNode/DataNode 集群在不同共识协议和数据模型下的写入性能。
# 具体步骤：
# 步骤一：准备待测 IoTDB 集群包和 benchmark 工具。
# 步骤二：部署 ConfigNode、DataNode 和 benchmark 节点。
# 步骤三：按协议和数据模型修改集群配置并启动集群。
# 步骤四：启动 benchmark 执行集群写入压测并监控运行状态。
# 步骤五：采集 benchmark 结果和集群指标，回写数据库并备份测试现场。
#登录用户名
ACCOUNT=root
IoTDB_PW=TimechoDB@2021
test_type=cluster_insert_2
# TDE is enabled by default. The password comes from the exported TimechoDB wallet environment variable.
TDE_ENABLED="${CLUSTER_INSERT_2_TDE:-true}"
TDE_WALLET_DIR="${CLUSTER_INSERT_2_TDE_WALLET_DIR:-/data/cluster/first-rest-test/tde-wallet}"
TDE_WALLET_PASSWORD="${TIMECHODB_KEY_WALLET_PASSWORD:-${CLUSTER_INSERT_2_TDE_WALLET_PASSWORD:-TimechoDB@2021}}"
TDE_WALLET_PASSWORD_ENV="TIMECHODB_KEY_WALLET_PASSWORD"
#初始环境存放路径
INIT_PATH=/root/zk_test
ATMOS_PATH=${INIT_PATH}/atmos-e
COMMON_DIR="${ATMOS_PATH}/script/common"
# shellcheck source=script/common/environment_common.sh
source "${COMMON_DIR}/environment_common.sh"
# shellcheck source=script/common/shell_common.sh
source "${COMMON_DIR}/shell_common.sh"
# shellcheck source=script/common/benchmark_runtime_common.sh
source "${COMMON_DIR}/benchmark_runtime_common.sh"
trap restore_test_type_file EXIT
BM_PATH=${INIT_PATH}/iot-benchmark
BUCKUP_PATH=/nasdata/repository/cluster_insert_2
REPOS_PATH=/nasdata/repository/master
#测试数据运行路径
TEST_PATH=/data/cluster/first-rest-test
TEST_DATANODE_PATH=${TEST_PATH}/DN/apache-iotdb
TEST_CONFIGNODE_PATH=${TEST_PATH}/CN/apache-iotdb

validate_tde_settings() {
	case "${TDE_ENABLED}" in
		true|false) ;;
		*) echo "CLUSTER_INSERT_2_TDE must be true or false" >&2; return 1 ;;
	esac
	if [ "${TDE_ENABLED}" != "true" ]; then
		return 0
	fi
	if [ -z "${TDE_WALLET_PASSWORD}" ]; then
		echo "CLUSTER_INSERT_2_TDE_WALLET_PASSWORD must be set when TDE is enabled" >&2
		return 1
	fi
	if [ -z "${TDE_WALLET_DIR}" ] || [[ ! "${TDE_WALLET_DIR}" =~ ^/[A-Za-z0-9._/-]+$ ]]; then
		echo "CLUSTER_INSERT_2_TDE_WALLET_DIR must be an absolute path containing only letters, digits, dots, underscores, slashes, and hyphens" >&2
		return 1
	fi
	if [[ "${TDE_WALLET_DIR}" == *"/../"* || "${TDE_WALLET_DIR}" == */.. || "${TDE_WALLET_DIR}" == *"/./"* ]]; then
		echo "CLUSTER_INSERT_2_TDE_WALLET_DIR must not contain relative path components" >&2
		return 1
	fi
	if [[ "${TDE_WALLET_DIR}" == *$'\n'* || "${TDE_WALLET_DIR}" == *$'\r'* || "${TDE_WALLET_PASSWORD}" == *$'\n'* || "${TDE_WALLET_PASSWORD}" == *$'\r'* ]]; then
		echo "TDE wallet path and password must not contain line breaks" >&2
		return 1
	fi
	if [[ "${TDE_WALLET_DIR}" == "/" || "${TDE_WALLET_DIR}" == "${TEST_PATH}" ]]; then
		echo "TDE wallet directory must not be the filesystem root or TEST_PATH itself" >&2
		return 1
	fi
	if ! [[ "${TDE_WALLET_PASSWORD_ENV}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
		echo "Invalid TDE wallet password environment variable name" >&2
		return 1
	fi
}

validate_tde_settings || exit 2
readonly TDE_TESTS_ENABLED="${TDE_ENABLED}"
# 1. org.apache.iotdb.consensus.simple.SimpleConsensus
# 2. org.apache.iotdb.consensus.ratis.RatisConsensus
# 3. org.apache.iotdb.consensus.iot.IoTConsensus
# 4. org.apache.iotdb.consensus.iot.IoTConsensusV2
protocol_class=(0 org.apache.iotdb.consensus.simple.SimpleConsensus org.apache.iotdb.consensus.ratis.RatisConsensus org.apache.iotdb.consensus.iot.IoTConsensus org.apache.iotdb.consensus.iot.IoTConsensusV2)
protocol_list=(111 223 222 224)
ts_list=(common aligned template tempaligned)

IP_list=(0 172.20.70.22 172.20.70.23 172.20.70.24 172.20.70.7 172.20.70.8 172.20.70.9)
D_IP_list=(0 172.20.70.22 172.20.70.23 172.20.70.24 172.20.70.7 172.20.70.8)
C_IP_list=(0 172.20.70.22 172.20.70.23 172.20.70.24 172.20.70.7 172.20.70.8)
B_IP_list=(0 172.20.70.9)
config_schema_replication_factor=(0 3 3 3 3 3 3)
config_data_replication_factor=(0 3 3 3 3 3 3)
config_node_config_nodes=(0 172.20.70.22:10710 172.20.70.22:10710 172.20.70.22:10710)
data_node_config_nodes=(0 172.20.70.22:10710 172.20.70.23:10710 172.20.70.24:10710)
Control=172.20.70.20

############mysql信息##########################
MYSQLHOSTNAME="111.200.37.158" #数据库信息
DBNAME="QA_ATM"  #数据库名称
TABLENAME="test_result_cluster_insert_2" #数据库中表的名称
TASK_TABLENAME="commit_history" #数据库中任务表的名称
############公用函数##########################
if [ "${PASSWORD}" = "" ]; then
echo "需要关注密码设置！"
fi
#echo "Started at: " date -d today +"%Y-%m-%d %H:%M:%S"
echo "检查iot-benchmark版本"
BM_NEW=$(cat ${BM_REPOS_PATH}/git.properties | grep git.commit.id.abbrev | awk -F= '{print $2}')
BM_OLD=$(cat ${BM_PATH}/git.properties | grep git.commit.id.abbrev | awk -F= '{print $2}')
if [ "${BM_OLD}" != "cat: git.properties: No such file or directory" ] && [ "${BM_OLD}" != "${BM_NEW}" ]; then
	rm -rf ${BM_PATH}
	cp -rf ${BM_REPOS_PATH} ${BM_PATH}
fi
# 初始化双集群写入测试的主机、路径和用例参数。
init_items() {
init_common_items
############定义监控采集项初始值##########################
test_date_time=0
ts_type=0
start_time=0
end_time=0
############定义监控采集项初始值##########################
}
local_ip=`ifconfig -a|grep inet|grep -v 127.0.0.1|grep -v inet6|awk '{print $2}'|tr -d "addr:"`
# 按错误类别发送双集群测试通知。
sendEmail() {
sendEmail=$(${TOOLS_PATH}/sendEmail.sh $1 >/dev/null 2>&1 &)
}
# 查找并停止遗留的 Benchmark 进程。
check_benchmark_pid() { # 检查benchmark的pid，有就停止
	monitor_pid=$(jps | grep App | awk '{print $1}')
	if [ "${monitor_pid}" = "" ]; then
		echo "未检测到监控程序！"
	else
		kill -9 ${monitor_pid}
		echo "BM程序已停止！"
	fi
}
# 查找并停止双集群节点上的 IoTDB 进程。
check_iotdb_pid() { # 检查iotdb的pid，有就停止
	iotdb_pid=$(jps | grep DataNode | awk '{print $1}')
	if [ "${iotdb_pid}" = "" ]; then
		echo "未检测到DataNode程序！"
	else
		kill -9 ${iotdb_pid}
		echo "DataNode程序已停止！"
	fi
	iotdb_pid=$(jps | grep ConfigNode | awk '{print $1}')
	if [ "${iotdb_pid}" = "" ]; then
		echo "未检测到ConfigNode程序！"
	else
		kill -9 ${iotdb_pid}
		echo "ConfigNode程序已停止！"
	fi
	iotdb_pid=$(jps | grep IoTDB | awk '{print $1}')
	if [ "${iotdb_pid}" = "" ]; then
		echo "未检测到IoTDB程序！"
	else
		kill -9 ${iotdb_pid}
		echo "IoTDB程序已停止！"
	fi
	echo "程序检测和清理操作已完成！"
}
# 部署编译产物并准备双集群测试目录。
set_env() { # 拷贝编译好的iotdb到测试路径
	if [ ! -d "${TEST_PATH}" ]; then
		mkdir -p ${TEST_PATH}
		mkdir -p ${TEST_PATH}/CN/apache-iotdb
		mkdir -p ${TEST_PATH}/DN/apache-iotdb
	else
		rm -rf ${TEST_PATH}
		mkdir -p ${TEST_PATH}
		mkdir -p ${TEST_PATH}/CN/apache-iotdb
		mkdir -p ${TEST_PATH}/DN/apache-iotdb
	fi

	cp -rf ${REPOS_PATH}/${commit_id}/apache-iotdb/* ${TEST_PATH}/CN/apache-iotdb/
	mkdir -p ${TEST_PATH}/CN/apache-iotdb/activation
	cp -rf ${ATMOS_PATH}/conf/${test_type}/license ${TEST_PATH}/CN/apache-iotdb/activation/
	cp -rf ${ATMOS_PATH}/conf/${test_type}/env ${TEST_PATH}/CN/apache-iotdb/.env

	cp -rf ${REPOS_PATH}/${commit_id}/apache-iotdb/* ${TEST_PATH}/DN/apache-iotdb/
}
# 配置双集群 IoTDB 内存参数并调整合并设置。
modify_iotdb_config() { # iotdb调整内存，关闭合并
	#修改IoTDB的配置
	sed -i "s/^#ON_HEAP_MEMORY=\"2G\".*$/ON_HEAP_MEMORY=\"20G\"/g" ${TEST_DATANODE_PATH}/conf/datanode-env.sh
	sed -i "s/^#ON_HEAP_MEMORY=\"2G\".*$/ON_HEAP_MEMORY=\"6G\"/g" ${TEST_CONFIGNODE_PATH}/conf/confignode-env.sh
	#清空配置文件
	# echo "只保留要修改的参数" > ${TEST_DATANODE_PATH}/conf/iotdb-system.properties
	#关闭影响写入性能的其他功能
	echo "enable_seq_space_compaction=false" >> ${TEST_DATANODE_PATH}/conf/iotdb-system.properties
	echo "enable_unseq_space_compaction=false" >> ${TEST_DATANODE_PATH}/conf/iotdb-system.properties
	echo "enable_cross_space_compaction=false" >> ${TEST_DATANODE_PATH}/conf/iotdb-system.properties
	#修改集群名称
	echo "cluster_name=IoTDB-Enterprise-20" >> ${TEST_CONFIGNODE_PATH}/conf/iotdb-system.properties
	echo "cluster_name=IoTDB-Enterprise-20" >> ${TEST_DATANODE_PATH}/conf/iotdb-system.properties
	#添加启动监控功能
	echo "cn_enable_metric=true" >> ${TEST_CONFIGNODE_PATH}/conf/iotdb-system.properties
	echo "cn_enable_performance_stat=true" >> ${TEST_CONFIGNODE_PATH}/conf/iotdb-system.properties
	echo "cn_metric_reporter_list=PROMETHEUS" >> ${TEST_CONFIGNODE_PATH}/conf/iotdb-system.properties
	echo "cn_metric_level=ALL" >> ${TEST_CONFIGNODE_PATH}/conf/iotdb-system.properties
	echo "cn_metric_prometheus_reporter_port=9081" >> ${TEST_CONFIGNODE_PATH}/conf/iotdb-system.properties
	#添加启动监控功能
	echo "dn_enable_metric=true" >> ${TEST_DATANODE_PATH}/conf/iotdb-system.properties
	echo "dn_enable_performance_stat=true" >> ${TEST_DATANODE_PATH}/conf/iotdb-system.properties
	echo "dn_metric_reporter_list=PROMETHEUS" >> ${TEST_DATANODE_PATH}/conf/iotdb-system.properties
	echo "dn_metric_level=ALL" >> ${TEST_DATANODE_PATH}/conf/iotdb-system.properties
	echo "dn_metric_prometheus_reporter_port=9091" >> ${TEST_DATANODE_PATH}/conf/iotdb-system.properties
}
# 为 TVList 回归单独配置 DataNode JVM 参数，不改变前面的 benchmark 用例。
configure_tvlist_datanode_jvm_options() {
	local datanode_env="${TEST_DATANODE_PATH}/conf/datanode-env.sh"
	if [ ! -f "${datanode_env}" ]; then
		echo "DataNode JVM 配置文件不存在：${datanode_env}"
		return 1
	fi
	if ! grep -Fq -- "-XX:-UseCompressedOops" "${datanode_env}"; then
		printf '\n%s\n' 'JAVA_OPTS="${JAVA_OPTS:-} -XX:-UseCompressedOops"' >> "${datanode_env}"
	fi
}

configure_tde() {
	local config_file=""
	for config_file in \
		"${TEST_CONFIGNODE_PATH}/conf/iotdb-system.properties" \
		"${TEST_DATANODE_PATH}/conf/iotdb-system.properties"; do
		printf '%s\n' \
			'enable_tde=true' \
			'key_management_type=wallet' \
			"wallet_dir=${TDE_WALLET_DIR}" >> "${config_file}"
	done
}

wait_for_remote_process() {
	local host="$1"
	local process_name="$2"
	local attempt=""
	for ((attempt = 1; attempt <= 60; attempt++)); do
		if ssh "${ACCOUNT}@${host}" "jps | grep -w '${process_name}' | grep -v grep >/dev/null"; then
			return 0
		fi
		sleep 2
	done
	echo "${process_name} did not start on ${host}" >&2
	return 1
}

wait_for_seed_wallet() {
	local host="$1"
	local attempt=""
	local wallet_file=""
	for ((attempt = 1; attempt <= 60; attempt++)); do
		wallet_file=$(ssh "${ACCOUNT}@${host}" \
			"if [ -d '${TDE_WALLET_DIR}' ]; then find '${TDE_WALLET_DIR}' -type f -print -quit; fi" 2>/dev/null) || return 1
		if [ -n "${wallet_file}" ]; then
			echo "Seed ConfigNode created a wallet file at ${wallet_file}"
			return 0
		fi
		if ! ssh "${ACCOUNT}@${host}" "jps | grep -w ConfigNode | grep -v grep >/dev/null"; then
			echo "Seed ConfigNode stopped before its wallet was created on ${host}" >&2
			return 1
		fi
		sleep 2
	done
	echo "Seed ConfigNode did not create wallet files in ${TDE_WALLET_DIR}" >&2
	return 1
}

distribute_tde_wallet() {
	local seed_host="${C_IP_list[1]}"
	local run_id="$$.${RANDOM}.${RANDOM}"
	local target_host=""
	local target_staging=""
	local target_backup=""
	local node_index=""

	if ! ssh "${ACCOUNT}@${seed_host}" \
		"find '${TDE_WALLET_DIR}' -type f -print -quit | grep -q ."; then
		echo "Seed ConfigNode wallet is missing" >&2
		return 1
	fi
	echo "Distributing the Seed ConfigNode wallet over authenticated SCP"

	for ((node_index = 1; node_index <= 5; node_index++)); do
		target_host="${D_IP_list[${node_index}]}"
		if [ "${target_host}" = "${seed_host}" ]; then
			continue
		fi
		target_staging="${TDE_WALLET_DIR}.cluster_insert_2_stage_${run_id}"
		target_backup="${TDE_WALLET_DIR}.cluster_insert_2_backup_${run_id}"
		if ! ssh "${ACCOUNT}@${target_host}" \
			"test ! -e '${target_backup}' && mkdir -m 700 -- '${target_staging}'"; then
			echo "Unable to prepare a private wallet staging directory on ${target_host}" >&2
			return 1
		fi
		if ! scp -3 -rp "${ACCOUNT}@${seed_host}:${TDE_WALLET_DIR}/." \
			"${ACCOUNT}@${target_host}:${target_staging}/"; then
			ssh "${ACCOUNT}@${target_host}" "rm -rf -- '${target_staging}'" >/dev/null 2>&1
			echo "Failed to distribute the Seed ConfigNode wallet to ${target_host}" >&2
			return 1
		fi
		if ! ssh "${ACCOUNT}@${target_host}" \
			"find '${target_staging}' -type f -print -quit | grep -q ."; then
			ssh "${ACCOUNT}@${target_host}" "rm -rf -- '${target_staging}'" >/dev/null 2>&1
			echo "Seed ConfigNode wallet copy is empty on ${target_host}" >&2
			return 1
		fi
		if ! ssh "${ACCOUNT}@${target_host}" \
			"if [ -e '${TDE_WALLET_DIR}' ]; then mv -- '${TDE_WALLET_DIR}' '${target_backup}' || exit 1; fi; if ! mv -- '${target_staging}' '${TDE_WALLET_DIR}'; then if [ -e '${target_backup}' ]; then mv -- '${target_backup}' '${TDE_WALLET_DIR}'; fi; exit 1; fi"; then
			ssh "${ACCOUNT}@${target_host}" "rm -rf -- '${target_staging}'" >/dev/null 2>&1
			echo "Failed to install the Seed wallet on ${target_host}" >&2
			return 1
		fi
		echo "Seed ConfigNode wallet installed on ${target_host}"
		ssh "${ACCOUNT}@${target_host}" "rm -rf -- '${target_backup}'" || {
			return 1
		}
	done
}

start_iotdb_node() {
	local host="$1"
	local start_command="$2"
	if [ "${TDE_ENABLED}" = "true" ]; then
		printf '%s\n' "${TDE_WALLET_PASSWORD}" | ssh "${ACCOUNT}@${host}" \
			"IFS= read -r ${TDE_WALLET_PASSWORD_ENV} || exit 1; export ${TDE_WALLET_PASSWORD_ENV}; ${start_command}"
	else
		ssh "${ACCOUNT}@${host}" "${start_command}"
	fi
}

# 根据协议版本选择双集群 Benchmark 使用的客户端类。
set_protocol_class() {
	config_node=$1
	schema_region=$2
	data_region=$3
	#设置协议
	echo "config_node_consensus_protocol_class=${protocol_class[${config_node}]}" >> ${TEST_CONFIGNODE_PATH}/conf/iotdb-system.properties
	echo "schema_region_consensus_protocol_class=${protocol_class[${schema_region}]}" >> ${TEST_CONFIGNODE_PATH}/conf/iotdb-system.properties
	echo "data_region_consensus_protocol_class=${protocol_class[${data_region}]}" >> ${TEST_CONFIGNODE_PATH}/conf/iotdb-system.properties
	#设置协议
	echo "config_node_consensus_protocol_class=${protocol_class[${config_node}]}" >> ${TEST_DATANODE_PATH}/conf/iotdb-system.properties
	echo "schema_region_consensus_protocol_class=${protocol_class[${schema_region}]}" >> ${TEST_DATANODE_PATH}/conf/iotdb-system.properties
	echo "data_region_consensus_protocol_class=${protocol_class[${data_region}]}" >> ${TEST_DATANODE_PATH}/conf/iotdb-system.properties
}
# 通过远程命令配置并启动双集群节点和 Benchmark 负载。
setup_nCmD() {
while getopts 'c:d:t:' OPT; do
    case $OPT in
        c) config_num="$OPTARG";;
        d) data_num="$OPTARG";;
		t) bm_num="$OPTARG";;
        ?) echo "ERROR";;
    esac
done
###检查参数
if [[ "$config_num" == '' ]] || [[ "$data_num" == '' ]]
then
  echo "Enter the number of ConfigNodes and datanodes to start."
  exit -1
fi
#拼接config_node参数
dcn_str=''
for (( j = 1; j <= ${config_num}; j++ ))
do
	if [ "$dcn_str" == '' ]; then
		dcn_str=${data_node_config_nodes[${j}]}
	else
		dcn_str=${dcn_str},${data_node_config_nodes[${j}]}
	fi
done
echo "开始重置环境！"
for (( i = 1; i < ${#IP_list[*]}; i++ ))
do
	#ssh ${ACCOUNT}@${IP_list[${i}]} "killall -u ${ACCOUNT} > /dev/null 2>&1 &"
	#ssh ${ACCOUNT}@${IP_list[${i}]} "sudo init 6"
	#ssh ${ACCOUNT}@${IP_list[${i}]} "ps -ef | grep java | grep -v grep | grep '^root' | awk '{print $2}' | xargs kill -9 > /dev/null 2>&1 &"
	#ssh ${ACCOUNT}@${IP_list[${i}]} "sudo sync"
	#ssh ${ACCOUNT}@${IP_list[${i}]} "sudo echo 3 > /proc/sys/vm/drop_caches"
	ssh ${ACCOUNT}@${IP_list[${i}]} "sudo reboot"
done
sleep 180
for (( i = 1; i < ${#IP_list[*]}; i++ ))
do
	echo "setting env to ${IP_list[${i}]} ..."
	#删除原有路径下所有
	ssh ${ACCOUNT}@${IP_list[${i}]} "rm -rf ${TEST_PATH}"
	ssh ${ACCOUNT}@${IP_list[${i}]} "mkdir -p ${TEST_PATH}"
	#复制三项到客户机
	scp -r ${TEST_PATH}/* ${ACCOUNT}@${IP_list[${i}]}:${TEST_PATH}/
done
for ((j = 1; j <= $bm_num; j++)); do
	ssh ${ACCOUNT}@${B_IP_list[${j}]} "rm -rf ${BM_PATH}/logs"
	ssh ${ACCOUNT}@${B_IP_list[${j}]} "rm -rf ${BM_PATH}/data"
done
echo "开始部署ConfigNode！"
for (( i = 1; i <= $config_num; i++ ))
do
	#修改IoTDB ConfigNode的配置
	ssh ${ACCOUNT}@${C_IP_list[${i}]} "echo \"cn_internal_address=${C_IP_list[${i}]}\" >> ${TEST_CONFIGNODE_PATH}/conf/iotdb-system.properties"
	ssh ${ACCOUNT}@${C_IP_list[${i}]} "echo \"cn_seed_config_node=${config_node_config_nodes[${i}]}\" >> ${TEST_CONFIGNODE_PATH}/conf/iotdb-system.properties"
	ssh ${ACCOUNT}@${C_IP_list[${i}]} "echo \"schema_replication_factor=${config_schema_replication_factor[${i}]}\" >> ${TEST_CONFIGNODE_PATH}/conf/iotdb-system.properties"
	ssh ${ACCOUNT}@${C_IP_list[${i}]} "echo \"data_replication_factor=${config_data_replication_factor[${i}]}\" >> ${TEST_CONFIGNODE_PATH}/conf/iotdb-system.properties"
done
echo "开始部署DataNode！"
for (( i = 1; i <= $data_num; i++ ))
do
	#修改IoTDB DataNode的配置
	ssh ${ACCOUNT}@${D_IP_list[${i}]} "echo \"dn_rpc_address=${D_IP_list[${i}]}\" >> ${TEST_DATANODE_PATH}/conf/iotdb-system.properties"
	ssh ${ACCOUNT}@${D_IP_list[${i}]} "echo \"dn_internal_address=${D_IP_list[${i}]}\" >> ${TEST_DATANODE_PATH}/conf/iotdb-system.properties"
	ssh ${ACCOUNT}@${D_IP_list[${i}]} "echo \"dn_seed_config_node=${dcn_str}\" >> ${TEST_DATANODE_PATH}/conf/iotdb-system.properties"
done
# Seed ConfigNode alone initializes the authoritative wallet before any other node starts.
if [ "${TDE_ENABLED}" = "true" ]; then
	echo "Starting Seed ConfigNode on ${C_IP_list[1]} to initialize the authoritative TDE wallet"
	start_iotdb_node "${C_IP_list[1]}" "${TEST_CONFIGNODE_PATH}/sbin/start-confignode.sh > /dev/null 2>&1 < /dev/null &" || return 1
	wait_for_remote_process "${C_IP_list[1]}" ConfigNode || return 1
	wait_for_seed_wallet "${C_IP_list[1]}" >/dev/null || return 1
	distribute_tde_wallet || return 1
	sleep 10
	for ((j = 2; j <= config_num; j++)); do
		echo "starting IoTDB ConfigNode on ${C_IP_list[${j}]} ..."
		start_iotdb_node "${C_IP_list[${j}]}" "${TEST_CONFIGNODE_PATH}/sbin/start-confignode.sh > /dev/null 2>&1 < /dev/null &" || return 1
		wait_for_remote_process "${C_IP_list[${j}]}" ConfigNode || return 1
	done
else
	for ((j = 1; j <= config_num; j++)); do
		echo "starting IoTDB ConfigNode on ${C_IP_list[${j}]} ..."
		ssh "${ACCOUNT}@${C_IP_list[${j}]}" "${TEST_CONFIGNODE_PATH}/sbin/start-confignode.sh > /dev/null 2>&1 < /dev/null &" || return 1
		sleep 10
	done
fi
#启动data_num个IoTDB DataNode节点
for (( j = 1; j <= $data_num; j++ ))
do
	echo "starting IoTDB DataNode on ${D_IP_list[${j}]} ..."
	if [ "${TDE_ENABLED}" = "true" ]; then
		start_iotdb_node "${D_IP_list[${j}]}" "${TEST_DATANODE_PATH}/sbin/start-datanode.sh -H ${TEST_DATANODE_PATH}/dn_dump.hprof > /dev/null 2>&1 < /dev/null &" || return 1
	else
		ssh "${ACCOUNT}@${D_IP_list[${j}]}" "${TEST_DATANODE_PATH}/sbin/start-datanode.sh -H ${TEST_DATANODE_PATH}/dn_dump.hprof > /dev/null 2>&1 < /dev/null &" || return 1
	fi
done
#等待60s，让服务器完成前期准备
sleep 60
#检查IoTDB ConfigNode节点
check_config_num=0
for (( j = 1; j <= $config_num; j++ ))
do
	for (( t_wait = 0; t_wait <= 3; t_wait++ ))
	do
	  str1=$(ssh ${ACCOUNT}@${C_IP_list[${j}]} "jps | grep -w ConfigNode | grep -v grep | wc -l")
	  if [ "$str1" = "1" ]; then
		echo "ConfigNode has been started on PC:${C_IP_list[${j}]}"
		check_config_num=$[${check_config_num}+1]
		break
	  else
		echo "ConfigNode has not been started on PC:${C_IP_list[${j}]}"
		sleep 30
		continue
	  fi
	done
done
#检查IoTDB DataNode节点
check_data_num=0
for (( j = 1; j <= $data_num; j++ ))
do
	for (( t_wait = 0; t_wait <= 3; t_wait++ ))
	do
	  str1=$(ssh ${ACCOUNT}@${D_IP_list[${j}]} "jps | grep -w DataNode | grep -v grep | wc -l")
	  if [ "$str1" = "1" ]; then
		echo "DataNode has been started on PC:${D_IP_list[${j}]}"
		check_data_num=$[${check_data_num}+1]
		break
	  else
		echo "DataNode has not been started on PC:${D_IP_list[${j}]}"
		sleep 30
		continue
	  fi
	done
done
#检查iotdb DataNode是否可连接节点
total_nodes=$(($config_num+$data_num))
for (( j = 1; j <= $data_num; j++ ))
do
	cluster_ready=0
	for (( t_wait = 1; t_wait <= 20; t_wait++ ))
	do
	  str1=$(ssh "${ACCOUNT}@${D_IP_list[${j}]}" "${TEST_DATANODE_PATH}/sbin/start-cli.sh -h ${D_IP_list[${j}]} -p 6667 -e \"show cluster\" | grep -F 'Total line number = ${total_nodes}'")
	  if [ "$str1" = "Total line number = ${total_nodes}" ]; then
		echo "All Nodes is ready"
		cluster_ready=1
		break
	  else
		echo "All Nodes is not ready.Please wait ..."
		sleep 3
		continue
	  fi
	done
	if [ "$cluster_ready" -ne 1 ]; then
	  echo "All Nodes is not ready!"
	  return 1
	fi
done

if [ "$check_config_num" == "$config_num" ] && [ "$check_data_num" == "$data_num" ]; then
	echo "All ${check_config_num} ConfigNodes and ${check_data_num} DataNodes have been started"
	#启动benchmark
	sleep 60
	if [ "$bm_num" != '' ];
	then
		for ((j = 1; j <= $bm_num; j++)); do
			ssh ${ACCOUNT}@${B_IP_list[${j}]} "rm -rf ${BM_PATH}"
			scp -r ${BM_PATH} ${ACCOUNT}@${B_IP_list[${j}]}:${BM_PATH}
			ssh ${ACCOUNT}@${B_IP_list[${j}]} "rm -rf ${BM_PATH}/conf/config.properties"
			scp -r ${BM_PATH}/conf/config.properties ${ACCOUNT}@${B_IP_list[${j}]}:${BM_PATH}/conf/config.properties
			#echo "启动BM： ${B_IP_list[${j}]} ..."
			ssh ${ACCOUNT}@${B_IP_list[${j}]} "cd ${BM_PATH};${BM_PATH}/benchmark.sh > /dev/null 2>&1 &" &
		done
		wait
		echo "All BMs have been started"
	fi
	else
		echo "IoTDB node startup incomplete (ConfigNodes=${check_config_num}/${config_num}, DataNodes=${check_data_num}/${data_num})" >&2
		return 1
fi
}
# 监控 Benchmark 执行并采集进程、文件句柄和线程指标。
monitor_test_status() { # 监控测试运行状态，获取最大打开文件数量和最大线程数
	while true; do
		flag=0
		for (( j = 1; j <= 1; j++ ))
		do
			str1=$(ssh ${ACCOUNT}@${B_IP_list[${j}]} "jps | grep -w App | grep -v grep | wc -l" 2>/dev/null)
			if [ "$str1" = "1" ]; then
				echo "测试未结束:${B_IP_list[${j}]}"  > /dev/null 2>&1 &
			else
				echo "测试已结束:${B_IP_list[${j}]}"
				flag=$[${flag}+1]
			fi
		done
		now_time=$(date -d today +"%Y-%m-%d %H:%M:%S")
		t_time=$(($(date +%s -d "${now_time}") - $(date +%s -d "${start_time}")))
		if [ $t_time -ge 30000 ]; then
			echo "测试失败"
			end_time=-1
			cost_time=-1
			ssh ${ACCOUNT}@${B_IP_list[1]} "mkdir -p ${BM_PATH}/data/csvOutput"
			ssh ${ACCOUNT}@${B_IP_list[1]} "touch ${BM_PATH}/data/Stuck_result.csv"
			array1="INGESTION ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1 ,-1"
			for ((i=0;i<100;i++))
			do
				ssh ${ACCOUNT}@${B_IP_list[1]} "echo $array1 >> ${BM_PATH}/data/Stuck_result.csv"
			done
			break
		fi
		if [ "$flag" = "1" ]; then
			end_time=$(date -d today +"%Y-%m-%d %H:%M:%S")
			cost_time=$(($(date +%s -d "${end_time}") - $(date +%s -d "${start_time}")))
			break
		fi
	done
}
# 查询监控服务并解析指定时间点的单项指标。
function get_single_index() {
    # 获取 prometheus 单个指标的值
    local end=$2
    local url="http://${METRIC_SERVER}/api/v1/query"
    local data_param="--data-urlencode query=$1 --data-urlencode 'time=${end}'"
    index_value=$(curl -G -s $url ${data_param} | jq '.data.result[0].value[1]'| tr -d '"')
	if [[ "$index_value" == "null" || -z "$index_value" ]]; then
		index_value=0
	fi
	echo ${index_value}
}
# 汇总两端 IoTDB 数据目录大小及顺序、乱序文件数量。
collect_monitor_data() { # 收集iotdb数据大小，顺、乱序文件数量
	TEST_IP=$1
	dataFileSize=0
	walFileSize=0
	numOfSe0Level=0
	numOfUnse0Level=0
	maxNumofOpenFiles=0
	maxNumofThread_C=0
	maxNumofThread_D=0
	maxNumofThread=0
	#调用监控获取数值
	dataFileSize=$(get_single_index "sum(file_global_size{instance=~\"${D_IP_list[${TEST_IP}]}:9091\"})" $m_end_time)
	dataFileSize=`awk 'BEGIN{printf "%.2f\n",'$dataFileSize'/'1048576'}'`
	dataFileSize=`awk 'BEGIN{printf "%.2f\n",'$dataFileSize'/'1024'}'`
	numOfSe0Level=$(get_single_index "sum(file_global_count{instance=~\"${D_IP_list[${TEST_IP}]}:9091\",name=\"seq\"})" $m_end_time)
	numOfUnse0Level=$(get_single_index "sum(file_global_count{instance=~\"${D_IP_list[${TEST_IP}]}:9091\",name=\"unseq\"})" $m_end_time)
	maxNumofThread_C=$(get_single_index "max_over_time(process_threads_count{instance=~\"${D_IP_list[${TEST_IP}]}:9081\"}[$((m_end_time-m_start_time))s])" $m_end_time)
	maxNumofThread_D=$(get_single_index "max_over_time(process_threads_count{instance=~\"${D_IP_list[${TEST_IP}]}:9091\"}[$((m_end_time-m_start_time))s])" $m_end_time)
	let maxNumofThread=${maxNumofThread_C}+${maxNumofThread_D}
	maxNumofOpenFiles=$(get_single_index "max_over_time(file_count{instance=~\"${D_IP_list[${TEST_IP}]}:9091\",name=\"open_file_handlers\"}[$((m_end_time-m_start_time))s])" $m_end_time)
	walFileSize=$(get_single_index "max_over_time(file_size{instance=~\"${D_IP_list[${TEST_IP}]}:9091\",name=~\"wal\"}[$((m_end_time-m_start_time))s])" $m_end_time)
	walFileSize=`awk 'BEGIN{printf "%.2f\n",'$walFileSize'/'1048576'}'`
	walFileSize=`awk 'BEGIN{printf "%.2f\n",'$walFileSize'/'1024'}'`
	maxCPULoad=$(get_single_index "max_over_time(sys_cpu_load{instance=~\"${TEST_IP}:9091\"}[$((m_end_time-m_start_time))s])" $m_end_time)
	avgCPULoad=$(get_single_index "avg_over_time(sys_cpu_load{instance=~\"${TEST_IP}:9091\"}[$((m_end_time-m_start_time))s])" $m_end_time)
	maxDiskIOOpsRead=$(get_single_index "rate(disk_io_ops{instance=~\"${TEST_IP}:9091\",disk_id=~\"vdc\",type=~\"read\"}[$((m_end_time-m_start_time))s])" $m_end_time)
	maxDiskIOOpsWrite=$(get_single_index "rate(disk_io_ops{instance=~\"${TEST_IP}:9091\",disk_id=~\"vdc\",type=~\"write\"}[$((m_end_time-m_start_time))s])" $m_end_time)
	maxDiskIOSizeRead=$(get_single_index "rate(disk_io_size{instance=~\"${TEST_IP}:9091\",disk_id=~\"vdc\",type=~\"read\"}[$((m_end_time-m_start_time))s])" $m_end_time)
	maxDiskIOSizeWrite=$(get_single_index "rate(disk_io_size{instance=~\"${TEST_IP}:9091\",disk_id=~\"vdc\",type=~\"write\"}[$((m_end_time-m_start_time))s])" $m_end_time)
}
# 备份双集群写入测试数据、配置和日志。
backup_test_data() { # 备份测试数据
	sudo rm -rf ${BUCKUP_PATH}/$1/${commit_date_time}_${commit_id}_${protocol_class}
	sudo mkdir -p ${BUCKUP_PATH}/$1/${commit_date_time}_${commit_id}_${protocol_class}
    sudo rm -rf ${TEST_DATANODE_PATH}/data
	sudo mv ${TEST_DATANODE_PATH} ${BUCKUP_PATH}/$1/${commit_date_time}_${commit_id}_${protocol_class}
	sudo cp -rf ${BM_PATH}/data/csvOutput ${BUCKUP_PATH}/$1/${commit_date_time}_${commit_id}_${protocol_class}
}
# 将双集群测试配置部署到目标节点目录。
mv_config_file() { # 移动配置文件
	rm -rf ${BM_PATH}/conf/config.properties
	cp -rf ${ATMOS_PATH}/conf/${test_type}/$1/$2 ${BM_PATH}/conf/config.properties
}
# 执行一次双集群写入测试并汇总结果与监控数据。
test_operation() {
	ts_type=$1
	data_type=$2
	protocol_class=$3
	echo "开始测试${ts_type}时间序列！"
	#复制当前程序到执行位置
	set_env || return 1
	modify_iotdb_config || return 1
	if [ "${TDE_ENABLED}" = "true" ]; then
		configure_tde || return 1
	fi
	if [ "${protocol_class}" = "111" ]; then
		set_protocol_class 1 1 1
	elif [ "${protocol_class}" = "222" ]; then
		set_protocol_class 2 2 2
	elif [ "${protocol_class}" = "223" ]; then
		set_protocol_class 2 2 3
    elif [ "${protocol_class}" = "211" ]; then
        set_protocol_class 2 1 1
    elif [ "${protocol_class}" = "224" ]; then
        set_protocol_class 2 2 4
	else
		echo "协议设置错误！"
		return
	fi

	mv_config_file ${ts_type} ${data_type}
	if [ "${TDE_ENABLED}" = "true" ]; then
		data_type="tde_${data_type}"
	fi
	sed -i "s/^HOST=.*$/HOST=${D_IP_list[1]}/g" ${BM_PATH}/conf/config.properties
	setup_nCmD -c3 -d5 -t1 || return 1
	change_pwd=$(${TEST_DATANODE_PATH}/sbin/start-cli.sh -h ${D_IP_list[1]} -p 6667 -e "ALTER USER root SET PASSWORD '${IoTDB_PW}'")
	echo "测试开始！"
	start_time=`date -d today +"%Y-%m-%d %H:%M:%S"`
	m_start_time=$(date +%s)

	#等待1分钟
	sleep 60
	monitor_test_status
	m_end_time=$(date +%s)
	#测试结果收集写入数据库
	if [ ! -d "${BM_PATH}/TestResult/csvOutput/" ]; then
		mkdir -p ${BM_PATH}/TestResult/csvOutput/
	fi
	rm -rf ${BM_PATH}/TestResult/csvOutput/*
	scp -r ${ACCOUNT}@${B_IP_list[1]}:${BM_PATH}/data/csvOutput/*result.csv ${BM_PATH}/TestResult/csvOutput/
	for ((j = 1; j <= 5; j++)); do
		#收集启动后基础监控数据
		collect_monitor_data ${j}
		csvOutputfile=${BM_PATH}/TestResult/csvOutput/*result.csv
		read okOperation okPoint failOperation failPoint throughput <<<$(cat ${csvOutputfile} | grep ^INGESTION | sed -n '1,1p' | awk -F, '{print $2,$3,$4,$5,$6}')
		read Latency MIN P10 P25 MEDIAN P75 P90 P95 P99 P999 MAX <<<$(cat ${csvOutputfile} | grep ^INGESTION | sed -n '2,2p' | awk -F, '{print $2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12}')
		#cost_time=$(($(date +%s -d "${end_time}") - $(date +%s -d "${start_time}")))
		node_id=${j}
		insert_sql="insert into ${TABLENAME} (commit_date_time,test_date_time,commit_id,author,node_id,ts_type,okPoint,okOperation,failPoint,failOperation,throughput,Latency,MIN,P10,P25,MEDIAN,P75,P90,P95,P99,P999,MAX,numOfSe0Level,start_time,end_time,cost_time,numOfUnse0Level,dataFileSize,maxNumofOpenFiles,maxNumofThread,walFileSize,avgCPULoad,maxCPULoad,maxDiskIOSizeRead,maxDiskIOSizeWrite,maxDiskIOOpsRead,maxDiskIOOpsWrite,remark,protocol) values(${commit_date_time},${test_date_time},'${commit_id}','${author}',${node_id},'${ts_type}',${okPoint},${okOperation},${failPoint},${failOperation},${throughput},${Latency},${MIN},${P10},${P25},${MEDIAN},${P75},${P90},${P95},${P99},${P999},${MAX},${numOfSe0Level},'${start_time}','${end_time}',${cost_time},${numOfUnse0Level},${dataFileSize},${maxNumofOpenFiles},${maxNumofThread},${walFileSize},${avgCPULoad},${maxCPULoad},${maxDiskIOSizeRead},${maxDiskIOSizeWrite},${maxDiskIOOpsRead},${maxDiskIOOpsWrite},'${data_type}','${protocol_class}')"
		mysql -h${MYSQLHOSTNAME} -P${PORT} -u${USERNAME} -p${PASSWORD} ${DBNAME} -e "${insert_sql}"

		sudo mkdir -p ${BUCKUP_PATH}/${ts_type}/${commit_date_time}_${commit_id}_${data_type}_${protocol_class}/${j}/CN
		sudo mkdir -p ${BUCKUP_PATH}/${ts_type}/${commit_date_time}_${commit_id}_${data_type}_${protocol_class}/${j}/DN
		scp -r ${ACCOUNT}@${C_IP_list[${j}]}:${TEST_CONFIGNODE_PATH}/logs ${BUCKUP_PATH}/${ts_type}/${commit_date_time}_${commit_id}_${data_type}_${protocol_class}/${j}/CN
		scp -r ${ACCOUNT}@${C_IP_list[${j}]}:${TEST_DATANODE_PATH}/logs ${BUCKUP_PATH}/${ts_type}/${commit_date_time}_${commit_id}_${data_type}_${protocol_class}/${j}/DN
	done
	for (( i = 1; i < ${#IP_list[*]}; i++ ))
	do
		pid3=$(ssh ${ACCOUNT}@${IP_list[${i}]} "${TEST_DATANODE_PATH}/sbin/stop-standalone.sh > /dev/null 2>&1 &")
	done
	sleep 10
	sudo cp -rf ${BM_PATH}/TestResult/csvOutput/* ${BUCKUP_PATH}/${ts_type}/${commit_date_time}_${commit_id}_${data_type}_${protocol_class}/
	sudo scp -r ${ACCOUNT}@${B_IP_list[1]}:${BM_PATH}/logs ${BUCKUP_PATH}/${ts_type}/${commit_date_time}_${commit_id}_${data_type}_${protocol_class}/
}

# 备份各 DataNode 上的 OOM heap dump，并将副本路径追加到回归日志。
backup_tvlist_prealloc_dumps() {
	local log_dir="$1"
	local log_file="$2"
	local dump_file="${TEST_DATANODE_PATH}/dn_dump.hprof"
	local dump_state=""
	local dump_dir=""
	local node_index=""
	local backup_status=0

	for ((node_index = 1; node_index <= 5; node_index++)); do
		dump_dir="${log_dir}/${commit_date_time}_${commit_id}/node${node_index}"
		if dump_state=$(ssh "${ACCOUNT}@${D_IP_list[${node_index}]}" \
			"if [ -f '${dump_file}' ]; then printf present; else printf absent; fi"); then
			if [ "${dump_state}" = "present" ]; then
				if ! mkdir -p "${dump_dir}" || \
					! scp "${ACCOUNT}@${D_IP_list[${node_index}]}:${dump_file}" "${dump_dir}/dn_dump.hprof"; then
					echo "DataNode ${D_IP_list[${node_index}]} dump 备份失败" | tee -a "${log_file}"
					backup_status=1
				else
					echo "DataNode ${D_IP_list[${node_index}]} dump 已备份到 ${dump_dir}/dn_dump.hprof" | tee -a "${log_file}"
				fi
			else
				echo "DataNode ${D_IP_list[${node_index}]} 未发现 OOM dump" | tee -a "${log_file}"
			fi
		else
			echo "无法检查 DataNode ${D_IP_list[${node_index}]} 的 dump 文件" | tee -a "${log_file}"
			backup_status=1
		fi
	done
	return "${backup_status}"
}

# 在现有 benchmark 用例结束后重启 3C5D 集群并运行 TVList 内存回归。
run_tvlist_prealloc_regression() {
	local repro_local="${INIT_PATH}/tvlist-prealloc-repro-client"
	local repro_remote="${INIT_PATH}/tvlist-prealloc-repro-client"
	local log_dir="${BUCKUP_PATH}/tvlist-prealloc"
	local log_file="${log_dir}/${commit_date_time}_${commit_id}.log"
	local nodes=""
	local metrics_urls=""
	local client_status=0
	local client_copy_status=0
	local heap_script_copy_status=0
	local heap_status=0
	local dump_backup_status=0
	local stop_status=0
	local node_index=""
	local status=0
	local datanode_count=$((${#D_IP_list[*]} - 1))
	# DataNode heap is configured to 20G above. Use the 16 GB recommendation's
	# lower bound (4,000 devices per DataNode), scaled for this 3C5D cluster.
	local wide_devices="${TVLIST_WIDE_DEVICES:-$((4000 * datanode_count))}"
	local wide_cols="${TVLIST_WIDE_COLS:-500}"
	local max_obj_array_mb="${TVLIST_MAX_OBJ_ARRAY_MB:-256}"
	local max_obj_to_double_ratio="${TVLIST_MAX_OBJ_TO_DOUBLE_RATIO:-1.5}"

	if [ ! -f "${repro_local}/bin/run.sh" ]; then
		echo "TVList 回归启动脚本不存在：${repro_local}/bin/run.sh"
		return 1
	fi
	if [ ! -f "${repro_local}/tools/check_datanode_heap.sh" ]; then
		echo "TVList DataNode 堆检查脚本不存在：${repro_local}/tools/check_datanode_heap.sh"
		return 1
	fi

	mkdir -p "${log_dir}" || return 1
	echo "开始 TVList 预分配内存回归测试（3C5D，协议 223，宽表设备=${wide_devices}，列数=${wide_cols}）"
	set_env || return 1
	modify_iotdb_config || return 1
	configure_tvlist_datanode_jvm_options || return 1
	set_protocol_class 2 2 3 || return 1
	if ! (OPTIND=1; setup_nCmD -c3 -d5 -t0); then
		echo "3C5D 集群启动失败，检查并备份已生成的 OOM dump。" | tee -a "${log_file}"
		backup_tvlist_prealloc_dumps "${log_dir}" "${log_file}" || true
		for ((node_index = 1; node_index < ${#D_IP_list[*]}; node_index++)); do
			ssh "${ACCOUNT}@${D_IP_list[${node_index}]}" \
				"${TEST_DATANODE_PATH}/sbin/stop-standalone.sh > /dev/null 2>&1" || true
		done
		sleep 10
		return 1
	fi

	for ((node_index = 1; node_index <= 5; node_index++)); do
		if [ -n "${nodes}" ]; then
			nodes+=","
			metrics_urls+=","
		fi
		nodes+="${D_IP_list[${node_index}]}:6667"
		metrics_urls+="http://${D_IP_list[${node_index}]}:9091/metrics"
	done

	if ! ssh "${ACCOUNT}@${B_IP_list[1]}" "mkdir -p '${repro_remote}/tools'" || \
		! scp -r "${repro_local}" "${ACCOUNT}@${B_IP_list[1]}:${INIT_PATH}/"; then
		echo "TVList 客户端复制到 Benchmark 机器失败" | tee -a "${log_file}"
		client_copy_status=1
	fi
	for ((node_index = 1; node_index <= 5; node_index++)); do
		if ! ssh "${ACCOUNT}@${D_IP_list[${node_index}]}" "mkdir -p '${repro_remote}/tools'" || \
			! scp "${repro_local}/tools/check_datanode_heap.sh" \
				"${ACCOUNT}@${D_IP_list[${node_index}]}:${repro_remote}/tools/"; then
			echo "DataNode ${D_IP_list[${node_index}]} 的堆检查脚本复制失败" | tee -a "${log_file}"
			heap_script_copy_status=1
		fi
	done

	if [ "${client_copy_status}" -eq 0 ]; then
		ssh "${ACCOUNT}@${B_IP_list[1]}" \
			"cd '${repro_remote}' && bash ./bin/run.sh --nodes '${nodes}' --user '${ACCOUNT}' --password '${IoTDB_PW}' --db-prefix root.cluster_insert_2_tvlist --dense-devices 20 --dense-cols 4 --dense-rows 400000 --wide-devices '${wide_devices}' --wide-cols '${wide_cols}' --cleanup-before true --cleanup-after false --metrics-url '${metrics_urls}'" \
			2>&1 | tee "${log_file}"
		client_status=${PIPESTATUS[0]}
	else
		client_status=1
	fi
	if [ "${client_status}" -ne 0 ]; then
		echo "TVList 客户端失败，退出码=${client_status}" | tee -a "${log_file}"
	fi

	for ((node_index = 1; node_index <= 5; node_index++)); do
		echo "检查 DataNode ${D_IP_list[${node_index}]} 的 Object[] 堆占用" | tee -a "${log_file}"
		if [ "${heap_script_copy_status}" -eq 0 ]; then
			ssh "${ACCOUNT}@${D_IP_list[${node_index}]}" \
				"bash -lc 'bash \"${repro_remote}/tools/check_datanode_heap.sh\" --max-obj-array-mb \"${max_obj_array_mb}\" --max-obj-to-double-ratio \"${max_obj_to_double_ratio}\"'" \
				2>&1 | tee -a "${log_file}"
			status=${PIPESTATUS[0]}
		else
			status=1
		fi
		if [ "${status}" -ne 0 ]; then
			heap_status=1
		fi
	done

	# OOM heap dump is generated on each DataNode. Back it up before stopping
	# the cluster so the next set_env cleanup cannot remove it.
	backup_tvlist_prealloc_dumps "${log_dir}" "${log_file}" || dump_backup_status=1

	# 本测试检查结束后关闭节点，恢复 benchmark 用例结束时的停机状态。
	for ((node_index = 1; node_index < ${#D_IP_list[*]}; node_index++)); do
		ssh "${ACCOUNT}@${D_IP_list[${node_index}]}" \
			"${TEST_DATANODE_PATH}/sbin/stop-standalone.sh > /dev/null 2>&1" || stop_status=1
	done
	sleep 10

	if [ "${client_status}" -ne 0 ] || [ "${heap_status}" -ne 0 ] || \
		[ "${dump_backup_status}" -ne 0 ] || [ "${stop_status}" -ne 0 ]; then
		echo "TVList 预分配内存回归测试失败（client=${client_status}, heap=${heap_status}, dumpBackup=${dump_backup_status}, stop=${stop_status}），详情见 ${log_file}"
		return 1
	fi
	echo "TVList 预分配内存回归测试通过，日志：${log_file}"
	return 0
}

# 将 TVList 回归结果写入结果表，复用本次任务最近一条 benchmark 记录的标识字段。
record_tvlist_prealloc_result() {
	local is_ok="$1"
	local tvlist_start_time="$2"
	local tvlist_end_time="$3"
	local tvlist_cost_time="$4"
	local insert_sql=""
	local inserted_rows=""

	insert_sql="INSERT INTO ${TABLENAME} (
		commit_date_time,test_date_time,commit_id,author,node_id,ts_type,
		okPoint,okOperation,failPoint,failOperation,throughput,Latency,MIN,P10,P25,MEDIAN,P75,P90,P95,P99,P999,MAX,numOfSe0Level,
		start_time,end_time,cost_time,numOfUnse0Level,dataFileSize,maxNumofOpenFiles,maxNumofThread,walFileSize,avgCPULoad,maxCPULoad,
		maxDiskIOSizeRead,maxDiskIOSizeWrite,maxDiskIOOpsRead,maxDiskIOOpsWrite,remark,protocol,isOk
	)
	SELECT
		commit_date_time,test_date_time,commit_id,author,node_id,ts_type,
		0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
		'${tvlist_start_time}','${tvlist_end_time}',${tvlist_cost_time},0,0,0,0,0,0,0,0,0,0,0,
		'tvlist-prealloc',protocol,${is_ok}
	FROM ${TABLENAME}
	WHERE commit_id='${commit_id}' AND COALESCE(remark, '') <> 'tvlist-prealloc'
	ORDER BY test_date_time DESC, node_id DESC
	LIMIT 1"

	mysql -h${MYSQLHOSTNAME} -P${PORT} -u${USERNAME} -p${PASSWORD} ${DBNAME} \
		-e "${insert_sql}" || return 1
	inserted_rows=$(mysql -N -B -h${MYSQLHOSTNAME} -P${PORT} -u${USERNAME} -p${PASSWORD} ${DBNAME} \
		-e "SELECT COUNT(*) FROM ${TABLENAME} WHERE commit_id='${commit_id}' AND remark='tvlist-prealloc' AND start_time='${tvlist_start_time}' AND end_time='${tvlist_end_time}'") || return 1
	if [ "${inserted_rows}" != "1" ]; then
		echo "TVList 结果记录写入失败，匹配到的记录数=${inserted_rows:-0}"
		return 1
	fi
	echo "TVList 结果记录已写入 ${TABLENAME}，remark=tvlist-prealloc，isOk=${is_ok}"
	return 0
}

##准备开始测试
echo "ontesting" > ${INIT_PATH}/test_type_file
query_sql="SELECT commit_id,',',author,',',commit_date_time,',' FROM ${TASK_TABLENAME} WHERE ${test_type} = 'retest' ORDER BY commit_date_time desc limit 1 "
result_string=$(mysql -h${MYSQLHOSTNAME} -P${PORT} -u${USERNAME} -p${PASSWORD} ${DBNAME} -e "${query_sql}")
commit_id=$(echo $result_string| awk -F, '{print $4}' | awk '{sub(/^ */, "");sub(/ *$/, "")}1')
author=$(echo $result_string| awk -F, '{print $5}' | awk '{sub(/^ */, "");sub(/ *$/, "")}1')
commit_date_time=$(echo $result_string | awk -F, '{print $6}' | sed s/-//g | sed s/://g | sed s/[[:space:]]//g | awk '{sub(/^ */, "");sub(/ *$/, "")}1')
##查询是否有复测任务
if [ "${commit_id}" = "" ]; then
	query_sql="SELECT commit_id,',',author,',',commit_date_time,',' FROM ${TASK_TABLENAME} WHERE ${test_type} is NULL ORDER BY commit_date_time desc limit 1 "
	result_string=$(mysql -h${MYSQLHOSTNAME} -P${PORT} -u${USERNAME} -p${PASSWORD} ${DBNAME} -e "${query_sql}")
	commit_id=$(echo $result_string| awk -F, '{print $4}' | awk '{sub(/^ */, "");sub(/ *$/, "")}1')
	author=$(echo $result_string| awk -F, '{print $5}' | awk '{sub(/^ */, "");sub(/ *$/, "")}1')
	commit_date_time=$(echo $result_string | awk -F, '{print $6}' | sed s/-//g | sed s/://g | sed s/[[:space:]]//g | awk '{sub(/^ */, "");sub(/ *$/, "")}1')
fi
if [ "${commit_id}" = "" ]; then
	sleep 60s
else
	update_sql="update ${TASK_TABLENAME} set ${test_type} = 'ontesting' where commit_id = '${commit_id}'"
	result_string=$(mysql -h${MYSQLHOSTNAME} -P${PORT} -u${USERNAME} -p${PASSWORD} ${DBNAME} -e "${update_sql}")
	echo "当前版本${commit_id}未执行过测试，即将编译后启动"
	init_items
	test_date_time=`date +%Y%m%d%H%M%S`
	# Run the established suite first with transparent encryption disabled.
	TDE_ENABLED=false
	########优先测试
	echo "开始测试普通时间序列顺序写入！"
	test_operation common seq_w 223
	echo "开始测试对齐时间序列顺序写入！"
	test_operation aligned seq_w 223
	test_operation aligned seq_w 222
	test_operation aligned seq_w 224
	echo "开始测试表模型时间序列顺序写入！"
	test_operation tablemode seq_w 223
	###############################普通时间序列###############################
	#echo "开始测试普通时间序列顺序写入！"
	#test_operation common seq_w 223
	echo "开始测试普通时间序列乱序写入！"
	test_operation common unseq_w 223
	#echo "开始测试普通时间序列顺序读写混合！"
	#test_operation common seq_rw 223
	#echo "开始测试普通时间序列乱序读写混合！"
	#test_operation common unseq_rw 223
	###############################对齐时间序列###############################
	#echo "开始测试对齐时间序列顺序写入！"
	#test_operation aligned seq_w 223
	#test_operation aligned seq_w 222
	echo "开始测试对齐时间序列乱序写入！"
	test_operation aligned unseq_w 223
	test_operation aligned unseq_w 222
	test_operation aligned unseq_w 224
	#echo "开始测试对齐时间序列顺序读写混合！"
	#test_operation aligned seq_rw 223
	#echo "开始测试对齐时间序列乱序读写混合！"
	#test_operation aligned unseq_rw 223
	###############################模板时间序列###############################
	#echo "开始测试模板时间序列顺序写入！"
	#test_operation template seq_w 223
	#echo "开始测试模板时间序列乱序写入！"
	#test_operation template unseq_w 223
	#echo "开始测试模板时间序列顺序读写混合！"
	#test_operation template seq_rw 223
	#echo "开始测试模板时间序列乱序读写混合！"
	#test_operation template unseq_rw 223
	###############################对齐模板时间序列###############################
	#echo "开始测试对齐模板时间序列顺序写入！"
	#test_operation tempaligned seq_w 223
	#echo "开始测试对齐模板时间序列乱序写入！"
	#test_operation tempaligned unseq_w 223
	#echo "开始测试对齐模板时间序列顺序读写混合！"
	#test_operation tempaligned seq_rw 223
	#echo "开始测试对齐模板时间序列乱序读写混合！"
	#test_operation tempaligned unseq_rw 223
	###############################表模型时间序列###############################
	#echo "开始测试表模型时间序列顺序写入！"
	#test_operation tablemode seq_w 223
	echo "开始测试表模型时间序列乱序写入！"
	test_operation tablemode unseq_w 223
	#echo "开始测试表模型时间序列顺序读写混合！"
	#test_operation tablemode seq_rw 223
	echo "开始测试表模型时间序列乱序读写混合！"
	test_operation tablemode unseq_rw 223
	###############################表模型（宽表）时间序列###############################
	echo "开始测试表模型（宽表）时间序列顺序写入！"
	test_operation tablemode seq_w_2 223
	echo "开始测试表模型（宽表）时间序列乱序写入！"
	test_operation tablemode unseq_w_2 223
	#echo "开始测试表模型（宽表）时间序列顺序读写混合！"
	#test_operation tablemode seq_rw_2 223
	echo "开始测试表模型（宽表）时间序列乱序读写混合！"
	test_operation tablemode unseq_rw_2 223
	###############################测试完成###############################
	tvlist_start_time=$(date -d today +"%Y-%m-%d %H:%M:%S")
	tvlist_start_epoch=$(date +%s)
	tvlist_is_ok=0
	if ! run_tvlist_prealloc_regression; then
		tvlist_is_ok=1
	fi
	tvlist_end_time=$(date -d today +"%Y-%m-%d %H:%M:%S")
	tvlist_end_epoch=$(date +%s)
	tvlist_cost_time=$((tvlist_end_epoch - tvlist_start_epoch))
	if ! record_tvlist_prealloc_result "${tvlist_is_ok}" "${tvlist_start_time}" "${tvlist_end_time}" "${tvlist_cost_time}"; then
		tvlist_is_ok=1
	fi
	if [ "${tvlist_is_ok}" -ne 0 ]; then
		echo "TVList 回归未通过，本任务标记为 OOMErr。"
		update_sql="update ${TASK_TABLENAME} set ${test_type} = 'OOMErr' where commit_id = '${commit_id}'"
		mysql -h${MYSQLHOSTNAME} -P${PORT} -u${USERNAME} -p${PASSWORD} ${DBNAME} -e "${update_sql}"
		update_sql02="update ${TASK_TABLENAME} set ${test_type} = 'skip' where ${test_type} is NULL and commit_date_time < '${commit_date_time}'"
		result_string=$(mysql -h${MYSQLHOSTNAME} -P${PORT} -u${USERNAME} -p${PASSWORD} ${DBNAME} -e "${update_sql02}")
		exit 1
	fi
	if [ "${TDE_TESTS_ENABLED}" = "true" ]; then
		TDE_ENABLED=true
		echo "开始执行透明加密性能测试"
		test_operation aligned seq_w 223 || exit 1
		test_operation tablemode seq_w 223 || exit 1
		#test_operation aligned seq_rw 223 || exit 1
		test_operation tablemode unseq_rw 223 || exit 1
		test_operation tablemode seq_w_2 223 || exit 1
	fi
	echo "本轮测试${test_date_time}已结束."
	update_sql="update ${TASK_TABLENAME} set ${test_type} = 'done' where commit_id = '${commit_id}'"
	result_string=$(mysql -h${MYSQLHOSTNAME} -P${PORT} -u${USERNAME} -p${PASSWORD} ${DBNAME} -e "${update_sql}")
	update_sql02="update ${TASK_TABLENAME} set ${test_type} = 'skip' where ${test_type} is NULL and commit_date_time < '${commit_date_time}'"
	result_string=$(mysql -h${MYSQLHOSTNAME} -P${PORT} -u${USERNAME} -p${PASSWORD} ${DBNAME} -e "${update_sql02}")
fi
echo "${test_type}" > ${INIT_PATH}/test_type_file
