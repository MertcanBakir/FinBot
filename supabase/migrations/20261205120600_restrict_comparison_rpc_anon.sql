-- Existing projects can grant anon EXECUTE explicitly through default privileges.
revoke execute on function public.get_portfolio_chart_return(uuid, text, text) from anon;
revoke execute on function public.get_portfolio_comparison_inputs(uuid, text, text) from anon;
