export const M3_ERROR_KIND = Object.freeze({
 LOGIN_REQUIRED:'LOGIN_REQUIRED',
 FORBIDDEN:'FORBIDDEN',
 NOT_FOUND:'NOT_FOUND',
 CONFLICT:'CONFLICT',
 UNAVAILABLE:'UNAVAILABLE',
 NETWORK:'NETWORK',
 UNKNOWN:'UNKNOWN'
});

export const M3_RECOVERY = Object.freeze({
 SIGN_IN:'SIGN_IN',
 GO_BACK:'GO_BACK',
 REFRESH_RESOURCE:'REFRESH_RESOURCE',
 RETRY:'RETRY',
 CHECK_THEN_RETRY:'CHECK_THEN_RETRY',
 NONE:'NONE'
});

const HTTP_KIND={
 401:M3_ERROR_KIND.LOGIN_REQUIRED,
 403:M3_ERROR_KIND.FORBIDDEN,
 404:M3_ERROR_KIND.NOT_FOUND,
 409:M3_ERROR_KIND.CONFLICT,
 503:M3_ERROR_KIND.UNAVAILABLE
};

const PRESENTATION={
 [M3_ERROR_KIND.LOGIN_REQUIRED]:{title:'登录已失效',recovery:M3_RECOVERY.SIGN_IN,recoveryLabel:'重新登录',retryable:false},
 [M3_ERROR_KIND.FORBIDDEN]:{title:'没有操作权限',recovery:M3_RECOVERY.NONE,recoveryLabel:null,retryable:false},
 [M3_ERROR_KIND.NOT_FOUND]:{title:'资源不存在',recovery:M3_RECOVERY.GO_BACK,recoveryLabel:'返回列表',retryable:false},
 [M3_ERROR_KIND.CONFLICT]:{title:'工单状态已变化',recovery:M3_RECOVERY.REFRESH_RESOURCE,recoveryLabel:'刷新状态',retryable:false},
 [M3_ERROR_KIND.UNAVAILABLE]:{title:'服务暂不可用',recovery:M3_RECOVERY.RETRY,recoveryLabel:'重试',retryable:true},
 [M3_ERROR_KIND.NETWORK]:{title:'网络连接失败',recovery:M3_RECOVERY.CHECK_THEN_RETRY,recoveryLabel:'检查后重试',retryable:true},
 [M3_ERROR_KIND.UNKNOWN]:{title:'请求失败',recovery:M3_RECOVERY.NONE,recoveryLabel:null,retryable:false}
};

function failureFor(kind,message){
 const presentation=PRESENTATION[kind];
 return {kind,message,retryable:presentation.retryable,recovery:presentation.recovery};
}

export function normalizeM3Error(error,fallbackMessage='请求失败'){
 const message=typeof error?.message==='string'&&error.message?error.message:fallbackMessage;

 if(error?.kind==='network') return failureFor(M3_ERROR_KIND.NETWORK,message);

 if(error?.kind==='http'){
  const kind=HTTP_KIND[error.status];
  if(kind) return failureFor(kind,message);
 }

 return failureFor(M3_ERROR_KIND.UNKNOWN,message);
}

export function presentM3Failure(failure){
 const presentation=PRESENTATION[failure?.kind]??PRESENTATION[M3_ERROR_KIND.UNKNOWN];
 return {
  title:presentation.title,
  message:failure?.message||'请求失败',
  recovery:presentation.recovery,
  recoveryLabel:presentation.recoveryLabel
 };
}
