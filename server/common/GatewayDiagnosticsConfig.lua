-- 网关协议日志诊断的文件默认配置(阶段A/B, 见根目录GATE_LOGGING_PLAN.md)
--
-- 默认值对齐现有行为: full 模式在全局 DEBUG 级别下照常打印协议正文
-- (原有 print_message 行为, 新增心跳过滤/登录脱敏/白名单), off 用于按需关闭。
-- 不自动切换现有部署配置; 发布环境可在 serverconf.lua 增加:
--   GATE_PACKETLOG = "off"
-- 或按方向精细配置:
--   GATE_PACKETLOG = { gate = { rx = "off", tx = "off" }, dgate = { rx = "off", tx = "off" } }
-- 运行时可用管理命令 S1 packetlog ... 覆盖(仅当前进程有效, 重启恢复文件默认值)。
--
-- 配置来源优先级: 进程env GATE_PACKETLOG > serverconf.GATE_PACKETLOG > 默认full。
-- env用于隔离测试或单进程注入(main_game可显式传递), 不修改部署文件;
-- status的mode.source区分来源: moon_env / file / default / runtime。

local moon = require("moon")
local serverconf = require("serverconf")

local M = {}

-- 阶段A/B支持的模式: off=只统计 / summary=摘要(INFO级元数据) / full=DEBUG级白名单正文
local MODES = { off = true, summary = true, full = true }

-- 文件默认模式
local DEFAULT_MODE = "full"

-- 阶段B容量与采样默认值(测试初值, 按压测调整):
--  * max_records_per_sec: 每秒诊断日志条数上限(超出部分抑制, 窗口末汇总一次)
--  * max_bytes_per_sec:   每秒诊断输出字节上限
--  * max_decode_packet_size: 允许诊断解外层的单包大小, 超大包只留方向/连接标识/长度
--  * sample_rate: 采样率, 1=全采, N=每N条采样1条(确定性)
-- 限制只作用于诊断日志输出, 不影响游戏消息收发与计量。
local DEFAULT_LIMITS = {
    max_records_per_sec = 200,
    max_bytes_per_sec = 256 * 1024,
    max_decode_packet_size = 16 * 1024,
    sample_rate = 1,
}

-- 阶段C限时追踪默认值(见GATE_LOGGING_PLAN.md第92行):
--  * default_sec:  未指定时长时的默认追踪秒数
--  * max_sec:      允许的最大追踪秒数
--  * max_targets:  每服务同时追踪的目标数上限
--  * 追踪容量限额(计划第78行"容量控制应分别限制全局诊断和限时追踪"):
--    与普通诊断limits数值独立(不共用池也不共用上限), 全量日志耗尽
--    普通预算时不影响追踪输出; set_limit只调普通限额
local DEFAULT_TRACE = {
    default_sec = 600,
    max_sec = 1800,
    max_targets = 20,
    max_records_per_sec = 200,
    max_bytes_per_sec = 256 * 1024,
    max_decode_packet_size = 16 * 1024,
}

local function copy_limits()
    local t = {}
    for k, v in pairs(DEFAULT_LIMITS) do
        t[k] = v
    end
    return t
end

local function copy_trace()
    local t = {}
    for k, v in pairs(DEFAULT_TRACE) do
        t[k] = v
    end
    return t
end

local function normalize_service_cfg(v)
    local t = { rx = DEFAULT_MODE, tx = DEFAULT_MODE }
    if type(v) == "string" then
        if MODES[v] then
            t.rx, t.tx = v, v
        end
        return t
    end
    if type(v) == "table" then
        if type(v.rx) == "string" and MODES[v.rx] then
            t.rx = v.rx
        end
        if type(v.tx) == "string" and MODES[v.tx] then
            t.tx = v.tx
        end
    end
    return t
end

---返回规范化配置:
---  { gate = {rx,tx}, dgate = {rx,tx}, ping_filter = bool,
---    limits = {...}, trace = {...}, source = "moon_env"|"file"|"default" }
function M.get()
    local cfg = {
        gate = normalize_service_cfg(nil),
        dgate = normalize_service_cfg(nil),
        -- 心跳过滤: 所有模式下默认不打印 PBPingCmd/PBPongCmd 正文
        -- (历史样本中心跳占协议日志条数约89.5%), 可用 S1 packetlog ping on 临时打开
        ping_filter = true,
        limits = copy_limits(),
        trace = copy_trace(),
        source = "default",
    }
    local user = serverconf and serverconf.GATE_PACKETLOG
    if type(user) == "table" then
        if user.gate then
            cfg.gate = normalize_service_cfg(user.gate)
        end
        if user.dgate then
            cfg.dgate = normalize_service_cfg(user.dgate)
        end
        if user.ping_filter == false then
            cfg.ping_filter = false
        end
        if type(user.trace) == "table" then
            for k, v in pairs(user.trace) do
                -- 容错(阶段C复核补齐6): 先取tointeger再比较, 数字字符串(如"60")
                -- 可接受, 非法值保持默认, 不阻止网关初始化
                local n = math.tointeger(v)
                if DEFAULT_TRACE[k] ~= nil and n and n >= 1 then
                    cfg.trace[k] = n
                end
            end
        end
        cfg.source = "file"
    elseif type(user) == "string" and MODES[user] then
        cfg.gate = normalize_service_cfg(user)
        cfg.dgate = normalize_service_cfg(user)
        cfg.source = "file"
    end

    -- 进程env覆盖(优先于serverconf): 跨服务共享, 隔离测试注入off启动用。
    -- 注意: moon.env不会从系统环境变量自动导入, 仅moon.env(k,v)显式写入生效
    local envv = moon.env("GATE_PACKETLOG")
    if type(envv) == "string" and MODES[envv] then
        cfg.gate = normalize_service_cfg(envv)
        cfg.dgate = normalize_service_cfg(envv)
        cfg.source = "moon_env"
    end
    return cfg
end

return M
