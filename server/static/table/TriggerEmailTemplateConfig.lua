---@class TriggerEmailTemplateConfig_cfg
---@field public id integer @ID
---@field public icon integer @邮件图标ID
---@field public type integer @邮件类型(UI标记)
---@field public title integer @邮件标题
---@field public content integer @邮件正文
---@field public signature integer @邮件署名
---@field public attachment table @附件
---@field public validity_period integer @邮件保存期（秒）
---@field public read_validity_period integer @已读邮件保存期（秒）
---@field public is_active integer @该邮件是否有效(0:false、1:true)
return {
[1000001] = { id=1000001,icon=1,type=1,title=1001,content=4001,signature=9000,attachment={[40001]=1,[40003]=3,[1]=1000},validity_period=604800,read_validity_period=604800,is_active=1 },
[1000002] = { id=1000002,icon=2,type=2,title=1002,content=4002,signature=9000,attachment={[40001]=1,[40003]=3,[1]=1000},validity_period=604800,read_validity_period=604800,is_active=1 },
[1000003] = { id=1000003,icon=3,type=3,title=1003,content=4003,signature=9000,attachment={[661132]=1,[661133]=1,[661134]=1,[661135]=1,[661136]=1,[661137]=1},validity_period=604800,read_validity_period=604800,is_active=1 },
[1000004] = { id=1000004,icon=4,type=4,title=1004,content=4004,signature=9000,attachment={[500027]=1},validity_period=604800,read_validity_period=604800,is_active=1 }
}