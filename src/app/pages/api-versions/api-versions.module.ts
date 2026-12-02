import { NgModule } from '@angular/core';
import { RouterModule } from '@angular/router';
import { SharedModule } from '../../shared/shared.module';
import { ApiVersionsPage } from './api-versions.page';

@NgModule({
  imports: [SharedModule, RouterModule.forChild([{ path: '', component: ApiVersionsPage }])],
  declarations: [ApiVersionsPage],
})
export class ApiVersionsPageModule {}
