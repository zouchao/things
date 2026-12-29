//! `#[derive(ToCommand)]`：从 `FfiCommand` 生成 `fn to_command(command: FfiCommand) ->
//! Result<Command, FfiError>`（N61，Stage 4c）。
//!
//! 约定：变体 `X` → `Command::X`，字段**同名直传**；unit 变体直传。非直传的地方逐字段标注：
//!
//! - 变体级 `#[to_command(wrap = NewTodo)]`：字段包进结构体 payload，`Command::X(NewTodo { … })`。
//! - 字段级 `#[to_command(into)]`：`field.into()`。
//! - 字段级 `#[to_command(option_into)]`：`field.map(Into::into)`。
//! - 字段级 `#[to_command(try_call = order_list)]`：`order_list(field)?`。
//! - 字段级 `#[to_command(call = repeat_spec)]`：`repeat_spec(field)`。
//!
//! （brief 里写的是 `fn = …`；`fn` 是 Rust 关键字，做不了 meta path，所以叫 `call` / `try_call`。）
//!
//! 穷尽性由构造保证：宏遍历枚举的**全部**变体生成 match，加一个 Ffi 变体就自动多一臂；
//! 核心侧名字或字段对不上就编译报错。同名直传不可能把字段映错——这正是消掉手写 match 的收益。
//!
//! 只消费 token：本 crate 不依赖 errand-ffi / errand-core，生成的代码落在 ffi crate 里，
//! 引用那边的 `Command` / `FfiError` / `NewTodo` / `EntryInput` 和几个 helper 函数。

use proc_macro::TokenStream;
use quote::quote;
use syn::{parse_macro_input, Data, DeriveInput, Fields, Ident};

/// 一个字段的转换方式。默认同名直传。
enum Conv {
    Plain,
    Into,
    OptionInto,
    Call(Ident),
    TryCall(Ident),
}

impl Conv {
    fn apply(&self, field: &Ident) -> proc_macro2::TokenStream {
        match self {
            Conv::Plain => quote!(#field),
            Conv::Into => quote!(#field.into()),
            Conv::OptionInto => quote!(#field.map(Into::into)),
            Conv::Call(f) => quote!(#f(#field)),
            Conv::TryCall(f) => quote!(#f(#field)?),
        }
    }
}

#[proc_macro_derive(ToCommand, attributes(to_command))]
pub fn derive_to_command(input: TokenStream) -> TokenStream {
    let input = parse_macro_input!(input as DeriveInput);
    expand(&input)
        .unwrap_or_else(syn::Error::into_compile_error)
        .into()
}

fn expand(input: &DeriveInput) -> syn::Result<proc_macro2::TokenStream> {
    if !input.generics.params.is_empty() {
        return Err(syn::Error::new_spanned(
            &input.generics,
            "ToCommand does not support generics",
        ));
    }
    let Data::Enum(data) = &input.data else {
        return Err(syn::Error::new_spanned(
            input,
            "ToCommand only applies to enums",
        ));
    };
    let name = &input.ident;

    let mut arms = Vec::new();
    let mut variant_names = Vec::new();
    for variant in &data.variants {
        let v = &variant.ident;
        variant_names.push(v.to_string());
        let wrap = variant_wrap(variant)?;
        let arm = match &variant.fields {
            Fields::Unit => quote!(#name::#v => Command::#v),
            Fields::Named(fields) => {
                let mut binds = Vec::new();
                let mut assigns = Vec::new();
                for field in &fields.named {
                    let f = field.ident.as_ref().expect("named field");
                    let conv = field_conv(field)?;
                    binds.push(quote!(#f));
                    let value = conv.apply(f);
                    assigns.push(quote!(#f: #value));
                }
                let body = match wrap {
                    Some(payload) => quote!(Command::#v(#payload { #(#assigns),* })),
                    None => quote!(Command::#v { #(#assigns),* }),
                };
                quote!(#name::#v { #(#binds),* } => #body)
            }
            Fields::Unnamed(_) => {
                return Err(syn::Error::new_spanned(
                    variant,
                    "ToCommand needs named fields (or a unit variant)",
                ))
            }
        };
        arms.push(arm);
    }

    Ok(quote! {
        fn to_command(command: #name) -> Result<Command, FfiError> {
            Ok(match command {
                #(#arms,)*
            })
        }

        /// 变体名清单（derive 生成）：守卫测试用它核对自己那张手写表有没有漏掉新变体。
        #[cfg(test)]
        const TO_COMMAND_VARIANTS: &[&str] = &[#(#variant_names),*];
    })
}

/// 变体级只认 `wrap = 结构体名`。
fn variant_wrap(variant: &syn::Variant) -> syn::Result<Option<Ident>> {
    let mut wrap = None;
    for attr in &variant.attrs {
        if !attr.path().is_ident("to_command") {
            continue;
        }
        attr.parse_nested_meta(|meta| {
            if meta.path.is_ident("wrap") {
                if wrap.is_some() {
                    return Err(meta.error("duplicate `wrap`"));
                }
                wrap = Some(meta.value()?.parse()?);
                Ok(())
            } else {
                Err(meta.error("expected `wrap = <struct>` on a variant"))
            }
        })?;
    }
    Ok(wrap)
}

/// 字段级只认 into / option_into / call / try_call，且最多一个。
fn field_conv(field: &syn::Field) -> syn::Result<Conv> {
    let mut conv = Conv::Plain;
    let mut seen = false;
    for attr in &field.attrs {
        if !attr.path().is_ident("to_command") {
            continue;
        }
        attr.parse_nested_meta(|meta| {
            if seen {
                return Err(meta.error("a field takes at most one to_command conversion"));
            }
            seen = true;
            if meta.path.is_ident("into") {
                conv = Conv::Into;
            } else if meta.path.is_ident("option_into") {
                conv = Conv::OptionInto;
            } else if meta.path.is_ident("call") {
                conv = Conv::Call(meta.value()?.parse()?);
            } else if meta.path.is_ident("try_call") {
                conv = Conv::TryCall(meta.value()?.parse()?);
            } else {
                return Err(meta.error(
                    "expected `into`, `option_into`, `call = <fn>` or `try_call = <fn>` on a field",
                ));
            }
            Ok(())
        })?;
    }
    Ok(conv)
}
